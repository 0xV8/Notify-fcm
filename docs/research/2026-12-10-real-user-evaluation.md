# Real-user evaluation, second round (2026-12-10)

This document has two passes. The first ran on commit `3783d01` and found one FAIL. The second, on the final code, commit `cbfc34e`, re-ran every scenario, re-tested that FAIL and added the scenarios for the four changes in `cbfc34e`. The tables below give the `cbfc34e` result; the `3783d01` result is kept where it differs.

In the first pass an independent tester exported commit `3783d01` (branch `release/v2.0.0`) with `git archive`, built `notify_fcm-2.0.0.gem` from the export with `gem build notify_fcm.gemspec` on Ruby 4.0.7, and installed that one gem file with `gem install --local --no-document --install-dir <empty dir>`, into a separate empty gem directory for each Ruby. Every script ran from a directory outside the repository, with `GEM_HOME` and `GEM_PATH` set to that gem directory, and without `-I`. Each script printed `Gem.loaded_specs['notify_fcm'].full_gem_path` first and refused to continue unless it lay inside the gem directory; every path printed was `.../gems-<ruby>/gems/notify_fcm-2.0.0`.

For the second pass the tester exported `cbfc34e` into a new directory, built `notify_fcm-2.0.0.gem` again with `gem build` on 4.0.7, deleted the old gem directories and installed that gem into fresh, empty ones for 4.0.7, 2.0.0, 2.4.10 and 3.3.14 (`diff -r` of the installed `lib` against the export's `lib` was empty). The scripts and the emulator launcher were the same, with the three new scripts below; the Docker runs used `--pull never`. notify_fcm 1.0.1 and its httparty were not reinstalled (1.0.1 did not change); its logs from the first pass were reused, and its YAML and Marshal dumps were written again for the cross-load check. Real Google was contacted again: the token exchange and the bogus-bearer send on 4.0.7 and 2.0 (6 more requests).

Credentials: no Firebase account was used. A fresh RSA key and a service-account JSON of Google's shape (project `notify-fcm-eval`, client e-mail `eval-sender@notify-fcm-eval.iam.gserviceaccount.com`) were generated for each emulator process. Authenticated sends went to the repository's Google emulator (`test/support/google_emulator.rb`), run as its own process by a small launcher that loads the installed gem (only the emulator's support files come from the export) and adds one introspection route (`/_sent`) so a script can see what reached the wire. Old code was pointed at the emulator the way a 1.x app configured HTTParty: an "initializer" loaded before the script puts `endpoint`, `token_uri` and `ca_file` into `NOTIFY_FCM.default_options`; the 1.x call sites are unchanged. The emulator scenarios ran with `--network none` (emulator and script in the same container). Real Google was reached from the host Ruby (host network) and from Ruby 2.0 (bridge network): the token exchange and a v1 send with a bogus bearer (6 requests), plus about 250 requests of the old 1.0.1 gem to the removed legacy endpoint with a fictitious key.

Rubies: 4.0.7 (host), 2.0.0-p648 (`ruby20-setup-ruby:ubuntu24.04`), 2.4.10 (`ruby:2.4-slim`) and 3.3.14 (`ruby:3.3-slim`), all local images, none pulled. The new-user path ran on 4.0.7 and 2.0.0; the old-user path on all four.

Earlier rounds: [2026-12-09 evaluation](2026-12-09-real-user-evaluation.md). Rules: [contract](../contracts/v2.0.0-contract.md), [compatibility audit](2026-12-09-compatibility-audit.md), [performance baseline](2026-12-09-performance-baseline.md).

## Scenarios

| # | Scenario | Result |
|---|---|---|
| 1 | README quick start on 4.0.7 and 2.0: `deliver` to a token, a topic and a condition; `Result` fields (`success?`, `status`, `name`, `message_id`, `token`, `error_code`, `retryable?`, `invalid_token?`) | PASS |
| 1 | `deliver_all`: `BatchResult` success and failure counts, order of `results`, `invalid_tokens`, `retry_tokens`, `pending_tokens`; stop on a payload error; `fid` target; quota tokens end up in `retry_tokens` | PASS |
| 2 | Credentials as a path, JSON String, Hash (String and Symbol keys), File, StringIO, Pathname, `GOOGLE_APPLICATION_CREDENTIALS` (with and without `credentials: nil`) | PASS |
| 2 | 14 malformed or unreadable sources (missing file, garbage, empty String, no `private_key`, bad PEM, wrong `type`, JSON array, Integer, a directory, no `client_email`, closed IO, mode 0 file, foreign `token_uri`, truncated JSON): all `ConfigurationError`, no key material in message or `#original`; no source at all also `ConfigurationError` | PASS |
| 2 | Legacy server keys (`AAAA...:APA91b...` of two lengths, `AIza` + 35): `LegacyApiKeyError`, key not echoed | PASS |
| 3 | `validate_only: true` on `deliver` and `deliver_all`: every request carried `validate_only: true`; a payload error is still reported; a normal client sends none | PASS |
| 4 | Unregistered token: `invalid_token?` true, 404 `UNREGISTERED`; the "not a valid FCM registration token" text: true | PASS |
| 4 | Payload error (`INVALID_ARGUMENT`, "Invalid value at message.data") and `SENDER_ID_MISMATCH`: never `invalid_token?` | PASS |
| 4 | 429: `retry_after` 60 (the server sent 7), not retried; 503 with `Retry-After: 7`: retried after 7.0 s, `retry_after` 7, `retryable?` | PASS |
| 5 | `inspect` of Client (with a Hash key, a `token_provider`, a proxy URL with password), Result and BatchResult; exception messages, `#original`, backtraces; `cause` (absent on Ruby 2.0); 7 failure kinds (echoing 400, echoing 403, 401, 403, garbage, hang-up, wrong key) | PASS |
| 5 | `Result#error_message` and `Result#raw` when a server echoes the access token in a 400. On `3783d01`: FAIL. On `cbfc34e`: three echoes (plain; every character as a `\uXXXX` escape in the raw body; inside an embedded JSON document with escaped quotes): `error_message`, `raw`, `name`, `error_code`, `error_status`, `message_id`, `token`, `inspect`, `BatchResult#error`, `BatchResult#inspect` and `retry_after` hold no token, and `error_message` and `raw` show `[FILTERED]`; the facade returns only 1.x names. 4.0.7, 2.0, 2.4 and 3.3 | PASS |
| 6 | Real `oauth2.googleapis.com/token` with the generated account: `AuthenticationError` "invalid_grant: Invalid grant: account not found", no key in the text (4.0.7 and 2.0) | PASS |
| 6 | Real `fcm.googleapis.com` with a bogus bearer through `token_provider:`: Google answers 401 `UNAUTHENTICATED`; the gem asked the provider a second time (the refresh), then raised `AuthenticationError` as the README says; `deliver_all` returned a BatchResult with that `error` and both tokens pending (4.0.7 and 2.0). A `curl` of the same request showed the 401 body | PASS |
| 7 | `deliver_all` with 1,000 tokens at the default concurrency: 990 delivered, 10 `invalid_tokens`, results in input order, exactly 1,000 sends and 1 token exchange; 0.35 s on 4.0.7, 1.7 s on 2.0 | PASS |
| 7 | One `Client` shared by 4 threads (50 `deliver` and one 100-token `deliver_all` each): no error, all 600 delivered, one token exchange | PASS |
| 7 | A client through a CONNECT proxy with credentials: delivered, two CONNECTs (token and send), `Proxy-Authorization` sent, a 407 proxy raises `TransportError` without the password | PASS |
| 8 | 1.x README usage on 4.0.7, 2.4, 3.3 and 2.0: `NOTIFY_FCM.new(key)`, the accessors, `send_notification(tokens)`, `fcm.send(tokens)`, `fcm.send(token)`; with a legacy key and the variable set it sends, with one notice naming the account (the notice for no service account is a separate one) | PASS |
| 8 | Without the variable: `{status: 'failed', response: 'Authentication Error!'}` and one notice; after `ENV['GOOGLE_APPLICATION_CREDENTIALS']` is set, the same object sends. Results identical on all four Rubies (apart from inspect format) | PASS |
| 8 | Argument errors `Body is missing`, `DeviceToken not Found`, and `Api Key not Found` for a nil key without the variable | PASS |
| 9 | 1.x result shapes: success, `NotRegistered`, `InvalidRegistration`, `InvalidParameters`, `MismatchSenderId`, `InvalidApnsCredential`; failed strings for 400, 401/403, 429/503, 500/502; Integer `multicast_id`; keys `multicast_id success failure canonical_ids results`; bad list elements (`''`, nil) get `InvalidRegistration` and the rest is sent; 100 tokens | PASS |
| 10 | `:timeout`, `:read_timeout` (`Net::ReadTimeout` after 0.3 s against a 1 s reply; 5 s timeout succeeds), `:http_proxyaddr/port` (closed port: `Errno::ECONNREFUSED`; working proxy: delivered), `:ssl_ca_file` (without a CA: `OpenSSL::SSL::SSLError`; with the option: delivered) | PASS |
| 10 | `dry_run: true` as an option and from a subclass's `build_body`; `to: '/topics/news'` and `condition:` from `build_body` reach v1 `topic` and `condition` and return `{'message_id' => ...}` | PASS |
| 11 | HTTParty-style configuration in a subclass body: `default_timeout 0.3` and `http_proxy` take effect; `headers`, `format`, `base_uri` accepted and ignored with one notice each; `NOTIFY_FCM.default_timeout` set after the subclass was defined reaches the subclass; `open_timeout`/`read_timeout`/`write_timeout` land in `default_options` | PASS |
| 12 | Subclass overriding `message_body`, `build_body`, `response_builder` and `parse_response`: the overrides run and reach the wire (`title`, `data`, `ttl`, `collapse_key`); a subclass with its own `attr_accessor :client, :dry_run` keeps its values and does not turn into a dry run | PASS |
| 13 | YAML dump and load (`YAML.unsafe_load`, or `YAML.load` on 2.0 and 2.4), Marshal dump and load, DelayedJob style `[object, ids]`: each reloaded object sends; a legacy key is not in the dump | PASS |
| 13 | The YAML and Marshal dumps written by real 1.0.1 (step 14) load in 2.0 and send, on all four Rubies | PASS |
| 17 | New: `NOTIFY_FCM.new(key, timeout: ENV['FCM_TIMEOUT'])` with the variable `"10"`; `timeout: 0`, `open_timeout: 0`, `write_timeout: -1`, `read_timeout: 0.0`; a subclass body with `default_timeout '5'`. Each ran in its own process: one notice ("NOTIFY_FCM ignores a timeout option that is not an Integer or a Float greater than zero"), no value in it, the send goes through (against a 1 s reply, so the timeout is not 0). On 4.0.7, 2.0, 2.4 and 3.3 | PASS |
| 17 | New: `timeout: 5` sends with no timeout notice; `timeout: 0.3` against a 1 s reply still raises `Net::ReadTimeout` | PASS |
| 18 | New: a 1.x subclass with its own `attr_accessor :image, :data, :click_action`: with the unchanged `message_body` its values are not sent (the wire holds only title, body and the default vibrate flag); its own `message_body` sends `image`, `data` and `click_action` (v1 `notification.image`, `data`, android `click_action`, apns `category`); its own `build_body` does the same; the facade's own `fcm.image=`, `data=` (`{'order_id' => 1234}` arrives as `"1234"`) and `click_action=` are sent. On all four Rubies | PASS |
| 19 | New: invalid UTF-8 from servers. An FCM error body with the escape `\udc80` (400 `INVALID_ARGUMENT`, 404 `UNREGISTERED`, 500, 403 `PERMISSION_DENIED`, and a 200 whose `name` holds it), through `deliver` and `deliver_all`, and a token-endpoint error body with it: only `Result`s, `AuthenticationError` and BatchResult errors come back, every field and message is valid UTF-8; the facade returns its usual 1.x values. On 4.0.7, 2.0, 2.4 and 3.3 | PASS |
| 20 | New: Ruby 2.0 (and 4.0.7, 2.4, 3.3) under `ruby -w`: a facade whose `image`, `data` and `click_action` were never set sends, with no `warning:` line from the gem (only the gem's own deprecation and notice lines) | PASS |
| 14 | Side by side with notify_fcm 1.0.1 (below) | PASS |
| 15 | Original reproductions (below) | PASS |
| 16 | Speed (below) | PASS |

Notes:

1. **No FAIL on `cbfc34e`.** The one FAIL of `3783d01` (server text in `Result`) is fixed; see "Failure" below. Four of the tester's own checks failed and were test mistakes, not gem faults: a foreign `token_uri` passed as an option (note 5), a proxy CONNECT count in a process whose token was cached (note 6), a test `build_body` that merged `message_body`'s `notification` over its own, which 1.x does too (`{...}.merge(options)`; with the merge order reversed the values were sent), and, on Ruby 2.0, two scripts that called `Hash#dig` and `String#match?`, which that Ruby lacks (rewritten and re-run).
2. **Retry timing.** The 503 `Retry-After: 7` scenario really waits 7.0 s; the batch with one 503 returned `retry_tokens == ['unavailable-2']` with `error` a `RequestError`. The 429 reply carried `Retry-After: 7` but the gem reported 60, which is the README's "at least 60 seconds".
3. **Bogus bearer on real FCM.** The README says a second 401 `UNAUTHENTICATED` raises `AuthenticationError`, so no `Result` with status 401 is returned. The exception text ("FCM rejected the access token again after a refresh") does not repeat the word `UNAUTHENTICATED`; the two calls of the token provider are the proof that the 401 was parsed.
4. **Shared token cache.** Two clients with the same `client_email` share a cached access token inside a process. A second client built with a different private key but the same e-mail therefore sent successfully without a new exchange. That is the documented shared cache (README), but note it when testing a wrong key: use a fresh process (a fresh process gave `invalid_grant: Invalid JWT Signature.`).
5. **`token_uri` in a file.** A foreign `token_uri` inside the credentials is refused (`credentials token_uri is not a Google token endpoint`). The same value passed as the `token_uri:` option is accepted by design (README: only the file is restricted). One check in the first script passed the option and so did not refuse; it was a test mistake and was repeated without the option.
6. **Proxy check on the facade.** A first check counted CONNECTs and saw only one because the access token was already cached in that process; a fresh process with `NotifyFcm::Client` saw two. The facade through a working proxy delivered.
7. **Ruby differences.** Results were the same on all four Rubies; only Ruby's own message texts differ (`Net::ReadTimeout` text, `Connection refused` text), and `Fixnum` or `Bignum` against `Integer` for the class name of `multicast_id` on 2.0 (a random 63-bit Integer, so either class; both are Integers). `cause` does not exist on 2.0 and the gem never relies on it.
8. **`NOTIFY_FCM.new(nil)` with the variable set.** 1.x raised `Api Key not Found` at send; 2.0 sends with the service account of the environment. NF-80 and the README ("with `GOOGLE_APPLICATION_CREDENTIALS` set ... nil, a server key") document this; without the variable 2.0 raises the 1.x error.
9. **YAML of a Hash.** An object built from a Hash holds the private key in its YAML and Marshal dump; one built from a path does not. The README says so and advises a path.
10. **Deprecation lines.** With `-W:deprecated` the two deprecation lines print once each; without it only the `NOTICE` lines print.

## Failure

### On `cbfc34e`: none

No scenario failed. FAIL 1 below is gone: with the three echo shapes above, `Result#error_message` is `"Token Bearer [FILTERED] denied"` (or `{"auth":"Bearer [FILTERED]"}`), `Result#raw` shows `[FILTERED]` in the same place, and the access token is in no field of any `Result` or `BatchResult`.

### On `3783d01` (fixed in `cbfc34e`)

**FAIL 1: `Result#error_message` and `Result#raw` carry unfiltered server text.** Exception messages, `BatchResult#error` and every `inspect` replace the access token with `[FILTERED]`, but a `Result` returned for an HTTP error status keeps the server's text as it came.

Reproduction (emulator route `echo_payload`, which answers a 400 whose message quotes the Bearer token; a proxy that echoes the request would do the same):

```ruby
fcm = NotifyFcm::Client.new(credentials: path, endpoint: url, token_uri: token_uri, ca_file: ca)
r = fcm.deliver('token' => 'echo_payload-1', 'notification' => { 'title' => 'x' })
r.error_message   # => "Token Bearer ya29.emulated-1 denied"
r.raw             # holds the same text
r.inspect         # clean: "#<NotifyFcm::Result status=400 error_code=\"INVALID_ARGUMENT\">"
fcm.deliver_all(%w[a echo_payload-2 b], 'notification' => { 'title' => 'x' }).error.message
                  # => "FCM request failed: INVALID_ARGUMENT (HTTP 400) Token Bearer [FILTERED] denied"
```

- **Documented?** No. The README promises that secrets "never appear in `inspect`, error messages or error causes", and NF-13 limits itself to `inspect`, exception messages and causes. Neither mentions `Result#error_message` or `#raw`.
- **Severity:** low and hypothetical: Google's FCM does not echo the bearer token in an error message; only a misbehaving proxy would.
- **Breaks working 1.x code?** No. The `NOTIFY_FCM` facade returns 1.x error names, not server text, and 1.x code has no `Result`.
- **Status:** fixed in `cbfc34e`, as above.

## Old-user path, side by side

The same unchanged scripts ran on 4.0.7, 2.4.10, 3.3.14 and 2.0.0 against notify_fcm 1.0.1 (installed from rubygems.org into separate empty gem directories) and against 2.0.0. 1.0.1 declares no dependency, so httparty was installed separately: the newest that loads on each Ruby was 0.25.1 (4.0.7, 3.3), 0.21.0 (2.4; its dependencies mini_mime 1.0.2, multi_xml 0.6.0 and mime-types 3.4.1 were installed by hand because the newest ones need Ruby 2.5 or 2.6) and 0.15.7 (2.0; mime-types 2.99.3, multi_xml 0.6.0, mini_mime 1.0.2). 1.0.1 has no emulator: it calls `https://fcm.googleapis.com/fcm/send`, which Google removed; a plain request there answers `404 text/html`.

| Call | 1.0.1 | 2.0.0 | Documented |
|---|---|---|---|
| `send_notification`, `send(tokens)`, `send(token)` with any key | `{}` (the 404 has no mapping) | `{status: 'success', response: {multicast_id (Integer), success, failure, canonical_ids: 0, results}}` with a service account; `{status: 'failed', response: 'Authentication Error!'}` without | README, audit |
| Per-token errors | none (the endpoint is gone) | `NotRegistered`, `InvalidRegistration`, `InvalidParameters`, `MismatchSenderId`, `InvalidApnsCredential` in `results` | README |
| `body` nil; empty ids | `ArgumentError: Body is missing`; `DeviceToken not Found` | same messages | audit |
| `new(nil)`, no variable | `ArgumentError: Api Key not Found` | same | NF-80 |
| `new(nil)`, variable set | `ArgumentError: Api Key not Found` | sends | NF-80, README |
| Server key, variable set | sends to the dead endpoint, `{}` | sends with the service account, one notice | README |
| `:timeout 0.3` against a slow server | `Net::ReadTimeout` | `Net::ReadTimeout` after 0.3 s | README |
| `:http_proxyaddr/port` on a closed port | `Errno::ECONNREFUSED` | `Errno::ECONNREFUSED` | README |
| `base_uri` in a subclass body | honoured (a bad host fails with `SocketError`) | accepted and ignored with one notice | README, audit |
| `headers`, `format` in a subclass body | accepted | accepted and ignored, one notice each | README |
| `default_timeout`, `http_proxy` in a subclass body; parent configured after the subclass | take effect (httparty) | take effect, same inheritance | README, audit |
| `write_timeout` class method | `NoMethodError` with httparty 0.15.7 on Ruby 2.0; a warning on 2.4 | accepted | README |
| `build_body`, `message_body`, `parse_response` (200, 400, 401, 503, 500, 404) | outputs listed in the script | identical outputs, including `{code: 404}` for a 404 | README |
| Subclass with `attr_accessor :client, :dry_run` | works | works, values kept | audit |
| YAML and Marshal round trip | works, send returns `{}` | works, send delivers | README |
| A 1.0.1 dump (YAML and Marshal) loaded in 2.0 | n/a | loads and sends, on all four Rubies | README, audit |
| `NOTIFY_FCM.post` and the other HTTParty request methods | work (dead endpoint) | `NoMethodError` | README, audit |
| Output on stderr | none (a write_timeout warning on 2.4) | the notices above; deprecation lines only with `-W:deprecated` | README |

Every difference found is in the README or the audit. Re-run on `cbfc34e`: the 2.0 results are the same on all four Rubies (apart from inspect format, Ruby's own message texts and `Fixnum` or `Bignum` against `Integer` on 2.0), and the 1.0.1 YAML and Marshal dumps load and send on all four.

## Original reproductions

On `cbfc34e` the results are the same as listed. `notify_fcm_repro.rb` ran as written (only the port argument), once with no service account and once with the initializer and the variable pointing at the emulator, plus a short extra script for the cases that need a service account.

| Bug seen with 1.x | 2.0.0 |
|---|---|
| `fcm.send(:title)` was routed to `send_notification` (1.x's `alias send`), so a Symbol call failed with 1.x's argument errors instead of calling the method | `Object#send`: returns `nil` (`"T"` once the title is set) |
| 200 with every token failed (the script's second case) | `{status: 'success', response: {... 'failure' => 2, 'results' => [{'error' => 'NotRegistered'}, {'error' => 'InvalidRegistration'}]}}` |
| A 404 from the server became `{}` | a 404 for a wrong project is reported per token as `InvalidParameters`; an unusable key as `Authentication Error!`; never `{}` |
| `options[:headers]` replaced the `Authorization` header (the request had none) | `headers` ignored with one notice; the send still carried a valid Bearer token and succeeded |
| `vibrate` and `priority` had no effect | `vibrate = false` and `priority = 'high'` reached the wire (`default_vibrate_timings: false`, `priority: HIGH`, `apns-priority: 10`) |
| `NOTIFY_FCM.post` to the removed legacy endpoint | `NoMethodError: undefined method 'post'` (documented; the script stops at its last line) |

## Speed

`bench/run.sh throughput` and `deliver` ran from the `cbfc34e` export on Ruby 4.0.7 with the installed gem's `lib` as the third argument (so the installed files were measured), and compared with the "After (phase 2)" tables. The host load average was about 2 (other work was running on the host), higher than in the first pass. This evaluation counts a figure more than 20% above the recorded one as a regression.

| | recorded | `3783d01` (pass 1, median) | `cbfc34e` (3 runs, median) |
|---|---|---|---|
| CPU µs/msg, concurrency 1 | 311 | 229 | 283 |
| CPU µs/msg, concurrency 8 | 376 | 325 | 360 |
| CPU µs/msg, concurrency 16 | 396 | 335 | 382 |
| CPU µs/msg, concurrency 32 | 433 | 375 | 429 |
| objects/msg, concurrency 1 / 8 / 16 / 32 | 216 / 217 / 218 / 220 | 217 / 218 / 219 / 221 | 232 / 233 / 234 / 236 |
| `deliver`, warm: wall, CPU, objects | 0.66 ms, 405 µs, 239 | 0.42 to 0.61 ms, 216 to 327 µs, 242 | 0.57 to 0.61 ms, 321 to 345 µs, 257 |
| `deliver`, first call | 12 to 21.7 ms | 6.6 to 9.9 ms | 9.5 to 10.7 ms |

- **CPU time:** no median is above the recorded figure. The highest single run is at concurrency 32: 409, 429 and 489 µs against 433; the 489 run was the third, with load about 2.3, and is 13% above, under the threshold.
- **Objects per message:** +15 against `3783d01` (217 to 232) and +16 against the recorded figures, 7% (7.4% at concurrency 1, 7.3% at 8, 7.3% at 16, 7.3% at 32), under the threshold. Warm `deliver` allocates 257 objects against the recorded 239 (+7.5%). The extra allocations come with the changes in `cbfc34e`.
- **Same-session comparison with `3783d01`** (two interleaved runs each, concurrency 1 / 8 / 16 / 32): `3783d01` 256 / 325 / 362 / 409 and 253 / 323 / 407 / 443 µs; `cbfc34e` 269 / 380 / 507 / 456 and 258 / 365 / 426 / 415 µs. Within the noise of this host (the concurrency 16 figure moved by 40% between two runs of the same code); `cbfc34e` is not systematically slower in CPU.
- **50 ms latency, 200 tokens:** CPU µs per message again swung between a fast and a slow state of the host: 662 to 779 / 701 to 874 / 782 to 1422 / 751 to 1504 (concurrency 1 / 8 / 16 / 32) against the recorded 589 / 710 / 788 / 1110, so some runs were above the recorded figure by more than 20%. In the same session `3783d01` gave 779 / 828 / 867 and 670 / 1311 / 1263 (concurrency 1 / 8 / 32) and `cbfc34e` 785 / 1178 / 1277, so the swing is the host's, as in the first pass, where the phase-1 tree showed the same. msg/s matched the recorded ones (19.5, about 150, 250 to 280, 410 to 470).

On the stable measures (CPU time without latency, objects per message, warm `deliver`) no figure is worse than the recorded one by more than 20%. The latency-table CPU figures are noted, not hidden.

## Verdict

**On `cbfc34e`: the gem works perfectly as documented; no FAIL remains.** notify_fcm 2.0.0, built from `cbfc34e` and installed from the gem file, does everything the README promises. The new client sends to tokens, topics and conditions and reports results, batches, retries, dry runs and errors correctly on Ruby 4.0.7 and 2.0. Every credential form works and every bad one raises `ConfigurationError` or `LegacyApiKeyError` without leaking key material. The real Google token endpoint answers `invalid_grant` and real FCM answers 401 `UNAUTHENTICATED` as the README describes. 1,000-token batches and a client shared by 4 threads are clean. The access token is filtered from `Result#error_message` and `#raw` as well as from exceptions, in plain, `\u`-escaped and nested-JSON echoes. Old 1.x code runs unchanged on 4.0.7, 2.4, 3.3 and 2.0, with the same results on all four, and every difference from 1.0.1 is in the README or the audit. The four changes of `cbfc34e` behave as intended: unusable timeout values are ignored with a notice that never shows the value, a 1.x subclass's own `image`, `data` and `click_action` are sent only by its own `message_body` or `build_body`, invalid UTF-8 from a server never produces an exception outside the documented ones, and a facade that never set `image`, `data` or `click_action` is warning-free under `ruby -w` on 2.0. All original reproductions are fixed.

Speed: median CPU per message is at or below the recorded figures; objects per message are 7% above them (232 against 216), within the 20% threshold. The CPU figures of the 50 ms latency table are noisy on this host, as in the first pass.

On the earlier commit `3783d01` the verdict was "works as documented with one low-severity gap": `Result#error_message` and `Result#raw` kept server text that other paths filtered. That gap is closed in `cbfc34e`.
