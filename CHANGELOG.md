# Changelog

## 0.4.0 - 2026-12-25

- **Native Streaming Engine (Zero `curl`)**: Replace all `/usr/bin/curl` subprocesses in `DownloadRunner` with native in-process `URLSessionDataDelegate` streaming over local HTTP and SOCKS5 proxies (including proxy authentication), plus 14-bucket throughput sparklines and TTFB tracking.
- **Three-Stage Progressive Funnel**:
  - **Stage 0 (Zero-Switch)**: Concurrently checks multi-sample jitter, timeout loss, and HTTP `expected`-status service reachability (`YouTube`, `TikTok`, `Disney+`, `OpenAI API`, `Google Gemini`, `GitHub API`, `Telegram`) without switching the active proxy group.
  - **Stage 1 (Fast Burst + Inline Route Check)**: Verifies `/connections` chains inline during a 1.5s burst transfer and prunes slow nodes early.
  - **Stage 2 (Finalists Only)**: Runs full steady-state and 4-connection Bufferbloat probes only on Top 3 contenders, cutting total runtime and outbound switches dramatically.
- **Scenario Scoring Profiles (`0–100`)**: Add nonlinear saturating + short-board gated scoring across **流媒体 / 下载**, **AI / 研发办公**, and **低延迟会议 / 游戏**, incorporating Bufferbloat (`ΔL`) and service unlock gates.
- **High-Multiplier Traffic Guard & Apple CDN**: Add noise-sanitized multiplier & region parser (`NodeMetadataParser`), automatic batch download protection for `> 1.5x` nodes (`8 MB` cap on manual single tests), billed vs physical traffic estimates, and **Apple CDN (`mensura.cdn-apple.com`)** preset.
- **Menu Bar Assistant & Streamlined Workbench UI**: Add `MenuBarExtra` popover window, dedicated sub-group non-disruption badges, zero-modal instant node switching with one-click Undo, and a compact 3-section workbench (`760pt` min width, 5-column high-signal node table, one-click current-node speed test, and popover options).
- **RULE-Mode Routing Safety & Diagnostics**: Automatically avoid selecting `GLOBAL` when Clash is in `RULE` mode, use native `CFNetwork` proxy dictionary keys, and surface explicit error reasons whenever download tests fail.
- **Modular Core & Swift Testing**: Extract `NodeMetadataParser`, `ScenarioScorer`, `BenchmarkEngine`, and `ReportExporter`, and migrate the 19-test suite to Swift 6 `Testing` for out-of-the-box CommandLineTools compatibility.

## 0.3.0 - 2026-11-13

- Replace per-request `curl` API calls with native in-process Unix socket and HTTP controller transport (supporting `Bearer` Secret and proxy credentials).
- Switch download speed tests to streaming steady-state measurement with warmup trimming, aligning single-connection and 4-connection metrics and enabling instant cancellation.
- Add loaded latency probing during 4-connection downloads, isolated 3-sample jitter measurement, and clear timeout vs untested node states.
- Support Selector group switching, nested Selector auto-resolution, Direct mode / rule bypass warnings, custom speed-test URLs, baseline current-node inclusion, filtered/single-node testing, and Markdown/CSV export.
- Restore the original node safely on app termination (`applicationShouldTerminate`) and discard results if an external switch occurs mid-download.
- Split core logic into `ClashNodeSelectorCore` and add unit tests in `ClashNodeSelectorTests`.
