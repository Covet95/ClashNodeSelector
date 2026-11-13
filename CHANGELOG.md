# Changelog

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

- Download tests currently use Cloudflare's speed endpoint.
- Upload throughput, UDP packet loss, loaded latency, and long-term history are not included yet.
- Two single-connection samples are suitable for shortlisting, not a statistical guarantee of long-term stability.
- The four-connection result is an application-level aggregate estimate and includes process/connection startup overhead.
- A candidate is not ranked when its actual Mihomo connection chain cannot be verified.
