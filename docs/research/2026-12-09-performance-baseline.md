# Performance baseline (2026-12-09)

**Setup:** Ruby 4.0.7, against the local Google emulator running in a separate process, so only client-side cost is counted. Numbers are medians of 3 runs.
**Caveat:** the host load average was 10 to 16, so wall times are noisy; CPU time and allocation counts are reliable.
**Profilers:** stackprof and memory_profiler, installed outside the repository.

## `deliver_all`, 2,000 tokens

| Concurrency | notify_fcm msg/s | CPU µs/msg | objects/msg | raw Net::HTTP msg/s | raw CPU µs/msg | raw objects/msg |
|---|---|---|---|---|---|---|
| 1 | 1721 | 366 | 214 | 1126 | 546 | 198 |
| 8 | 2153 | 454 | 215 | 1275 | 431 | 198 |
| 32 | 555 | 696 | 216 | 744 | 624 | 200 |

- **notify_fcm vs raw Net::HTTP:** within noise, with about 8% more objects.
- **The c=32 row** is limited by the single-process emulator and the GVL, not by the gem.

With 50 ms of latency added per send, which is realistic for an internet round trip:

| Concurrency | 1 | 4 | 8 | 16 | 32 | 64 |
|---|---|---|---|---|---|---|
| msg/s | 17.7 | 70 | 137 | 257 | 412 | 451 |

Throughput grows linearly up to about 32 concurrent connections.

## A single `deliver`
- **Token already cached:** 5.7 ms in total. Opening a TLS connection plus the POST takes 5.4 ms, while a POST on a warm connection takes 0.66 ms. Validation and JSON take 0.03 ms.
- **First call:** 10.2 ms. The token exchange takes 5.7 ms, of which RS256 signing is 1.0 ms.
- **Connections:** every `deliver` opened and closed its own connection.

## Where the time goes
- **Net::HTTP and OpenSSL** read and write: 77–81% of CPU. The gem's own code: 8–10%.
- **Hot lines in the gem:**
  - `message.rb` `envelope`: 5 µs and 5 objects per message;
  - `result.rb`: 2.2%;
  - JSON parsing: 1.3–1.6%;
  - the batch mutex: 1.3%.

## Decisions (phase 2)
- **Default `concurrency` 8 → 32** (NF-50). This is about 3× faster for large batches at real latency, and it keeps old `NOTIFY_FCM#send` calls with many tokens fast now that the multicast API is gone.
- **`deliver` reuses keep-alive connections** (NF-55). A warm send is 0.66 ms instead of 5.4 ms locally, and over the internet it saves the TCP and TLS round trips.
- **The CA store is built once** when `ca_file` or `ca_path` is given (NF-56). That saves about 0.4 ms of CPU per new TLS connection with a one-certificate file, and more with a bundle.
- **Not done:**
  - serialising the message once per batch: about 1% of CPU, and a byte-identical prototype showed nothing more to gain;
  - HTTP/2: it needs a dependency, as explained in FR-9 of the [API check](2026-12-09-fcm-v1-api-check.md).

## After (phase 2)

Scripts: `bench/` (`bench/run.sh throughput|deliver [LATENCY_MS [LIB_DIR]]`; not packaged, not run in CI). Same host, same Ruby 4.0.7,
emulator in its own process, medians of 3 runs, run back to back against the phase-1 tree (`c679909`) and the phase-2 tree. The host was
still shared and noisy, so **CPU µs and objects per message are the reliable columns**; msg/s moves by tens of percent between runs.

`deliver_all`, 1,000 tokens, no added latency:

| Concurrency | msg/s before → after | CPU µs/msg before → after | objects/msg before → after |
|---|---|---|---|
| 1 | 570 → 1697 | 507 → 311 | 214 → 216 |
| 8 | 1061 → 2373 | 510 → 376 | 215 → 217 |
| 16 | 1407 → 2169 | 502 → 396 | 216 → 218 |
| 32 | 1607 → 1961 | 511 → 433 | 218 → 220 |

The batch code path did not change, so differences in these two tables are mostly run-to-run noise on a loaded host; the stable result
is that nothing got slower and allocation per message is unchanged (about +2 objects for the `target` argument).

`deliver_all`, 200 tokens, 50 ms of latency per send (internet-like):

| Concurrency | msg/s before → after | CPU µs/msg before → after |
|---|---|---|
| 1 | 19.1 → 19.1 | 601 → 589 |
| 8 | 145 → 141 | 704 → 710 |
| 16 | 252 → 254 | 848 → 788 |
| 32 | 327 → 390 | 1239 → 1110 |

A single `deliver` (token cached, medians):

| | before | after |
|---|---|---|
| wall time, no latency | 5.55 ms | 0.66 ms |
| CPU per call | 3243 µs | 405 µs |
| objects per call | 341 | 239 |
| wall time with 50 ms latency | 64.7 ms | 53.1 ms |
| first call (token cache empty, new connection) | 14.0 ms | 12.0 to 21.7 ms (noise) |

A warm `deliver` is about 8× faster and uses 8× less CPU, because it no longer opens a TCP and TLS connection per call (NF-55); over the
internet it also saves the round trips of the TCP and TLS handshakes. The first call of a process still pays the token exchange and a
connection.
