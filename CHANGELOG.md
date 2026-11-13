# Changelog

## 0.3.0 - 2026-11-13

- Replace per-request `curl` API calls with native in-process Unix socket and HTTP controller transport (supporting `Bearer` Secret and proxy credentials).
- Switch download speed tests to streaming steady-state measurement with warmup trimming, aligning single-connection and 4-connection metrics and enabling instant cancellation.
- Add loaded latency probing during 4-connection downloads, isolated 3-sample jitter measurement, and clear timeout vs untested node states.
- Support Selector group switching, nested Selector auto-resolution, Direct mode / rule bypass warnings, custom speed-test URLs, baseline current-node inclusion, filtered/single-node testing, and Markdown/CSV export.
- Restore the original node safely on app termination (`applicationShouldTerminate`) and discard results if an external switch occurs mid-download.
- Split core logic into `ClashNodeSelectorCore` and add unit tests in `ClashNodeSelectorTests`.

## 0.2.0 - 2026-11-13

- Replace fixed 3 MB × 2 download checks with an adaptive single-connection test.
- Use a 1 MB pilot request to estimate a measurement chunk, bounded between 2 MB and 32 MB.
- Record two single-connection samples and calculate body throughput after first byte, excluding connection setup and time-to-first-byte.
- Add a four-connection concurrent download test and report aggregate throughput separately.
- Add repeated per-node latency samples and average consecutive latency difference as a jitter estimate.
- Inspect Mihomo `/connections` and verify the actual chain contains the candidate node before accepting speed results.
- Detect the selector group actually used by the speed-test domain; this also handles Mihomo Global mode.
- Keep the original selector choice and restore it after each candidate test. Stop if an external node change is detected.
- Show the maximum estimated download traffic before starting.

### Known limits

- Upload throughput, UDP packet loss, and long-term multi-day trend charts are not included yet.
- Default Cloudflare endpoint results can reflect route and peering to Cloudflare unless a custom URL is configured.
