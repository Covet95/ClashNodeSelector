# Clash Node Selector

A small native macOS utility for comparing the real download performance of nodes exposed by a local Clash Verge / Mihomo core.

## What it measures

1. **Availability and latency screening** — queries the Mihomo selector group's delay endpoint.
2. **Route verification** — makes a small request through the local mixed/HTTP/SOCKS proxy and inspects Mihomo's `/connections` API. A speed sample is accepted only when the observed proxy chain contains the candidate node.
3. **Latency and jitter estimate** — keeps the group delay sample and adds two per-node delay samples. Jitter is the mean absolute difference between consecutive samples.
4. **Adaptive single-connection download** — a 1 MB pilot estimates the transfer rate. The measured chunk is clamped to 2–32 MB, then downloaded twice. Throughput is calculated from bytes received divided by the body-transfer interval (`time_total - time_starttransfer`).
5. **Concurrent download** — four separate downloads run concurrently; their combined bytes divided by elapsed wall time produce an aggregate throughput estimate.

## Safety and traffic

- The app uses the existing local Mihomo Unix socket and local proxy port. It does not read or upload subscription URLs or credentials.
- The app temporarily changes the selected node in the selector group used by the speed-test domain.
- It restores the original selection after each candidate. If it detects an external selection change, it stops and preserves the user's choice.
- The confirmation dialog shows a conservative maximum traffic estimate before testing.
- Speed results are rejected if the observed connection chain does not include the candidate node.

## Build

```sh
swift build -c release
```

## Current limitations

This version is focused on download-based node selection. Upload throughput, UDP loss, loaded latency, multi-day sampling, and historical charts are not implemented. The Cloudflare endpoint is a single measurement destination, so results can also reflect the route and peering to that destination.
