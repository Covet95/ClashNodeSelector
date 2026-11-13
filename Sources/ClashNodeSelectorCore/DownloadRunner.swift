import Foundation

public struct DownloadRunner: Sendable {
    public init() {}

    public func streamDownload(
        url: String,
        proxyAddress: String,
        targetActiveDuration: Double,
        maxBytes: Double,
        maxWallTime: Int = 25,
        onProgress: (@Sendable (_ bytes: Double, _ instantBytesPerSec: Double?) -> Void)? = nil
    ) async throws -> StreamTrace {
        enum StopReason {
            case completed
            case timeWindowReached
            case byteBudgetReached
            case cancelled
        }

        final class RunnerState: @unchecked Sendable {
            let lock = NSLock()
            let launchTime: Double
            var firstByteTime: Double?
            var endTime: Double
            var totalBytes: Double = 0
            var ticks: [ThroughputTick] = []
            var stderrData = Data()
            var stopReason: StopReason = .completed
            var lastReportTime: Double = 0
            var terminateIssued = false
            var resumed = false

            init(launchTime: Double) {
                self.launchTime = launchTime
                self.endTime = launchTime
            }
        }

        let launchTime = ProcessInfo.processInfo.systemUptime
        let state = RunnerState(launchTime: launchTime)
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "--no-buffer",
            "--silent",
            "--show-error",
            "--fail",
            "--location",
            "--header", "Cache-Control: no-cache, no-store",
            "--noproxy", "",
            "--proxy", proxyAddress,
            "--connect-timeout", "8",
            "--max-time", String(maxWallTime),
            url
        ]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let terminateIfNeeded: @Sendable (StopReason) -> Void = { reason in
            state.lock.lock()
            if state.stopReason == .completed {
                state.stopReason = reason
            }
            let shouldTerminate = !state.terminateIssued
            state.terminateIssued = true
            state.lock.unlock()

            if shouldTerminate && process.isRunning {
                process.terminate()
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<StreamTrace, Error>) in
                let group = DispatchGroup()
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))

                // 1: process termination, 2: stdout EOF, 3: stderr EOF
                group.enter()
                group.enter()
                group.enter()

                let stdoutHandle = stdoutPipe.fileHandleForReading
                let stderrHandle = stderrPipe.fileHandleForReading

                stdoutHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        group.leave()
                        return
                    }

                    let now = ProcessInfo.processInfo.systemUptime
                    var shouldTerminateReason: StopReason?
                    var reportSnapshot: (Double, Double?)?

                    state.lock.lock()
                    state.totalBytes += Double(data.count)
                    state.endTime = now
                    if state.firstByteTime == nil {
                        state.firstByteTime = now
                    }
                    if state.ticks.isEmpty || (now - (state.ticks.last?.time ?? 0)) >= 0.04 {
                        state.ticks.append(ThroughputTick(time: now, bytes: state.totalBytes))
                    }
                    if let fb = state.firstByteTime {
                        if state.totalBytes >= maxBytes {
                            shouldTerminateReason = .byteBudgetReached
                        } else if (now - fb) >= targetActiveDuration {
                            shouldTerminateReason = .timeWindowReached
                        }
                        if now - state.lastReportTime >= 0.2 {
                            state.lastReportTime = now
                            let dt = now - fb
                            if dt >= 0.25 {
                                reportSnapshot = (state.totalBytes, state.totalBytes / dt)
                            }
                        }
                    }
                    state.lock.unlock()

                    if let reportSnapshot {
                        onProgress?(reportSnapshot.0, reportSnapshot.1)
                    }
                    if let reason = shouldTerminateReason {
                        terminateIfNeeded(reason)
                    }
                }

                stderrHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        group.leave()
                        return
                    }
                    state.lock.lock()
                    if state.stderrData.count < 16_384 {
                        state.stderrData.append(data.prefix(16_384 - state.stderrData.count))
                    }
                    state.lock.unlock()
                }

                timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
                timer.setEventHandler {
                    let now = ProcessInfo.processInfo.systemUptime
                    state.lock.lock()
                    let firstByte = state.firstByteTime
                    state.lock.unlock()

                    if let fb = firstByte, (now - fb) >= targetActiveDuration {
                        terminateIfNeeded(.timeWindowReached)
                    }
                }

                process.terminationHandler = { _ in
                    timer.cancel()
                    group.leave()
                }

                group.notify(queue: DispatchQueue.global(qos: .utility)) {
                    timer.cancel()
                    stdoutHandle.readabilityHandler = nil
                    stderrHandle.readabilityHandler = nil

                    state.lock.lock()
                    guard !state.resumed else {
                        state.lock.unlock()
                        return
                    }
                    state.resumed = true
                    let reason = state.stopReason
                    let totalBytes = state.totalBytes
                    let firstByte = state.firstByteTime ?? state.endTime
                    let endTime = state.endTime
                    var ticks = state.ticks
                    if totalBytes > 0, (ticks.last?.bytes ?? 0) < totalBytes {
                        ticks.append(ThroughputTick(time: endTime, bytes: totalBytes))
                    }
                    let stderrText = String(decoding: state.stderrData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    state.lock.unlock()

                    switch reason {
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    case .timeWindowReached, .byteBudgetReached:
                        if totalBytes > 0 {
                            continuation.resume(returning: StreamTrace(
                                launchTime: state.launchTime,
                                firstByteTime: firstByte,
                                endTime: endTime,
                                totalBytes: totalBytes,
                                ticks: ticks
                            ))
                        } else {
                            continuation.resume(throwing: MihomoError.invalidDownloadResponse)
                        }
                    case .completed:
                        if process.terminationStatus == 0 && totalBytes > 0 {
                            continuation.resume(returning: StreamTrace(
                                launchTime: state.launchTime,
                                firstByteTime: firstByte,
                                endTime: endTime,
                                totalBytes: totalBytes,
                                ticks: ticks
                            ))
                        } else if !stderrText.isEmpty {
                            continuation.resume(throwing: MihomoError.commandFailed(stderrText))
                        } else {
                            continuation.resume(throwing: MihomoError.invalidDownloadResponse)
                        }
                    }
                }

                do {
                    try process.run()
                    timer.resume()
                    if Task.isCancelled {
                        terminateIfNeeded(.cancelled)
                    }
                } catch {
                    timer.cancel()
                    stdoutHandle.readabilityHandler = nil
                    stderrHandle.readabilityHandler = nil
                    try? stdoutHandle.close()
                    try? stderrHandle.close()
                    state.lock.lock()
                    let canResume = !state.resumed
                    state.resumed = true
                    state.lock.unlock()
                    if canResume {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            terminateIfNeeded(.cancelled)
        }
    }

    public func startRouteProbeProcess(
        url: String,
        proxyAddress: String
    ) throws -> (process: Process, readStderr: @Sendable () -> String) {
        final class StderrBox: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()

            func append(_ data: Data) {
                lock.withLock {
                    if buffer.count < 8192 {
                        buffer.append(data.prefix(8192 - buffer.count))
                    }
                }
            }

            func string() -> String {
                lock.withLock {
                    String(decoding: buffer, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        let process = Process()
        let stderrPipe = Pipe()
        let stderrBox = StderrBox()

        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "--silent", "--show-error", "--fail", "--location",
            "--noproxy", "",
            "--proxy", proxyAddress,
            "--limit-rate", "32K",
            "--connect-timeout", "5",
            "--max-time", "10",
            "--output", "/dev/null",
            url
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        let stderrHandle = stderrPipe.fileHandleForReading
        stderrHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrBox.append(data)
        }

        try process.run()

        let readStderr: @Sendable () -> String = {
            stderrHandle.readabilityHandler = nil
            return stderrBox.string()
        }
        return (process, readStderr)
    }
}
