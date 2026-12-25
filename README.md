# Clash Node Selector (Clash 节点测速顾问)

A native macOS workbench and Menu Bar assistant for comparing the real-world scenario performance, service unlock reachability, and steady-state throughput of nodes exposed by a local Clash Verge / Mihomo core.

## Core Capabilities (v0.4)

1. **Three-Stage Progressive Funnel**
   - **Stage 0 (Zero-Switch Probe)**: Uses Mihomo's `/proxies/{node}/delay?expected=...` endpoint concurrently without switching your active proxy group to measure multi-sample jitter, timeout loss rate, and target service unlock status (`YouTube`, `TikTok`, `Disney+`, `OpenAI API`, `Google Gemini`, `GitHub API`, `Telegram`).
   - **Stage 1 (1.5s Fast Burst + Inline Route Verification)**: Streams data via native in-process `URLSession` (HTTP & SOCKS5 proxy support, zero `/usr/bin/curl` child processes) while concurrently verifying `/connections` route chains and pruning slow stragglers early.
   - **Stage 2 (Finalist Steady-State & Anti-Bufferbloat)**: Runs full steady-state single-stream, 4-stream parallel throughput, and mid-load latency probes (`ΔL` Bufferbloat detection) only on Top 3 finalists.
2. **Three Scenario Scoring Profiles (`0–100`)**
   - **流媒体 / 下载 (`Streaming`)**: Prioritizes steady-state single-stream and 4-stream throughput plus `YouTube / TikTok / Disney+` reachability.
   - **AI / 研发办公 (`AI & Dev`)**: Prioritizes `OpenAI` (`401` vs `403` verification), `Gemini` (`200` vs `302` region check), `GitHub API`, `Telegram`, and fast TTFB using lightweight `< 6 MB` bursts.
   - **低延迟会议 / 游戏 (`Real-Time`)**: Prioritizes low idle latency, low jitter, zero packet loss, and minimal Bufferbloat (`loadedDelayMs - delayMs`).
3. **High-Multiplier Traffic Guard & Anti-Gaming CDN**
   - Strips protocol noise (`Hysteria2`, `IPv6`, `HTTP/2`, `10Gbps`) before parsing traffic multipliers (`0.2x`, `[2x]`, `倍率:2.5`, `×3`). Automatically skips heavy downloads on `> 1.5x` nodes in batch runs and caps manual single-node high-multiplier tests at `8 MB`.
   - Supports one-click switching between **Cloudflare** and **Apple CDN (`mensura.cdn-apple.com`, macOS `networkQuality`)** to cross-check CDN peering optimization.
4. **Menu Bar Resident + Frictionless Undo UX**
   - Lives in the macOS Menu Bar even after closing the main workbench window, with one-click instant node switching and a non-blocking **Undo** banner.

## Build, Test & Package

```sh
swift test
swift build -c release
./scripts/package_app.sh --install
```

`./scripts/package_app.sh --install` builds `Clash测速助手.app`, signs it ad-hoc, and installs it to `~/Applications/Clash测速助手.app`.
