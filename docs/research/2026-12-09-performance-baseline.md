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

## After
To be added with the phase-2 change (CC-70), using the scripts in `bench/`.
