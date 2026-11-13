# Clash Node Selector

A native macOS utility for comparing the real download performance of nodes exposed by a local Clash Verge / Mihomo core.

## What it measures

1. **Availability and latency screening** — queries the selected Mihomo Selector group's delay endpoint and distinguishes timed-out nodes from untested nodes.
2. **Route verification** — sends a rate-limited probe through the local mixed/HTTP/SOCKS proxy and inspects Mihomo's `/connections` API via native Unix socket / HTTP IPC. A speed sample is accepted only when the observed proxy chain contains the candidate node.
3. **Isolated latency and jitter** — performs three isolated per-node delay samples (median and mean consecutive difference) to avoid bulk-screening burst skew.
4. **Steady-state single-connection download** — runs a short pilot check followed by two adaptive steady-state downloads (up to 3.5s active transfer / 32 MB each), trimming handshake and warmup windows.
5. **Concurrent download & loaded latency** — runs four concurrent downloads using the same post-handshake steady-state window and takes a loaded delay sample mid-transfer.

## Safety and traffic

- Supports local Mihomo Unix sockets and HTTP `external-controller` (with optional Secret and proxy auth). Does not read or upload subscription URLs or credentials.
- Temporarily switches the selected node only in the active Selector group, checks for external user changes before committing results, and restores the original selection after every candidate and on app quit.
- Shows a conservative maximum traffic estimate before testing and supports testing a single node, filtered nodes, or including the current node as a baseline.

## Build, Test & Package

```sh
swift test
swift build -c release
./scripts/package_app.sh --install
```

`./scripts/package_app.sh --install` packages `Clash测速助手.app` with `AppIcon.icns`, signs it ad-hoc, and installs it to `~/Applications/Clash测速助手.app`.

## Current limitations

This version focuses on download throughput and loaded HTTP 204 latency. Upload throughput, UDP packet loss, and multi-day historical charts are not implemented. Results depend on the configured speed-test endpoint (Cloudflare by default, or a custom URL in Settings).
