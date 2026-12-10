# Architecture overview

notify_fcm 2.0 is a small layered library with no runtime dependencies. Requirements are in
[the contract](../contracts/v2.0.0-contract.md); this page explains how the parts fit.

## Components (`lib/notify_fcm/`)

| Layer | File | Responsibility |
|---|---|---|
| Facade | `legacy.rb` | deprecated `NOTIFY_FCM`: the 1.x pipeline (`build_body` → `message_body` → `response_builder` → `parse_response`) with only the transport replaced by `Client#deliver_all`; HTTParty-style class configuration |
| API | `client.rb` | `Client#deliver` / `#deliver_all` / `#close`, `RetryPolicy`, batch workers, 401 refresh |
| Domain | `message.rb`, `result.rb` | validated message copy; `Result` / `BatchResult` and `invalid_token?` |
| Auth | `credentials.rb`, `jwt.rb`, `token_provider.rb`, `token_cache.rb` | service account, RS256 assertion, token exchange, process-wide cache |
| Transport | `connection.rb`, `connection_pool.rb` | one keep-alive HTTPS connection (`Net::HTTP`: timeouts, proxy, shared CA store, body cap, error translation); the idle-connection pool of `deliver` |
| Support | `errors.rb`, `deprecation.rb`, `version.rb` | error hierarchy, thread-safe warnings, version |

Dependencies point downwards only; `Client` is the one place that knows both FCM and OAuth.

## Send flow

1. `Client#deliver(message)` validates a copy of the message (`Message#single!`) and obtains an access token from the
   provider (`TokenProvider::ServiceAccount` reads the `TokenCache` first).
2. The token is exchanged by POSTing an RS256 JWT assertion to Google's token endpoint when the cache misses.
3. `POST /v1/projects/{id}/messages:send` with `Authorization: Bearer`. Every FCM response becomes a `Result`.
4. Retry rules: 429/500/502/503/504 and transport errors are retried with jittered backoff; `Retry-After` is a lower
   bound and a cut-off; `QUOTA_EXCEEDED` is returned to the caller. A 401 `UNAUTHENTICATED` without an FcmError detail
   invalidates the used token and retries once with a new one (not counted as a retry); a second one, or a 403
   `PERMISSION_DENIED`, raises `AuthenticationError`. A 401 carrying `THIRD_PARTY_AUTH_ERROR` is a per-token result.

## Connection reuse (`deliver`)

`Client` owns a `ConnectionPool` (at most `concurrency` idle connections, 30 s idle limit). `deliver` takes an idle
connection or opens one, and gives it back only after a complete response without `Connection: close`; a failed or timed
out request closes it instead, and any `TransportError` closes every idle connection, so a retry never reuses a suspect
socket. The pool remembers the process that owns its connections: a forked child drops them without closing (closing would
send the parent's TLS shutdown) and opens its own. The pool's Mutex guards the list only, never I/O. `deliver_all`
workers keep their own connections for the duration of the batch.

`Connection.build_store` turns `ca_file:` and `ca_path:` into one `OpenSSL::X509::Store` when the client is built, and
`Connection.proxy_arguments` turns `proxy:` into the arguments of `Net::HTTP.new`; both apply to FCM and the token endpoint.

## Facade flow (`NOTIFY_FCM#send_notification`)

1.x's checks, then `message_body` and `build_body` (overridable) produce the 1.x request body. `transport` maps it onto
one v1 message (`notification`, `data`, `priority`, `time_to_live`, ...), sends every usable token through `deliver_all`
(an element that is not a usable token becomes `InvalidRegistration` without a request) and turns the outcome into a
response object with the `code` and `body` that 1.x's `parse_response` reads, so `response_builder` and `parse_response`
run unchanged. A network failure re-raises its original exception, as in 1.x. Credentials that are not a service account
(a server key, nil) fall back to `GOOGLE_APPLICATION_CREDENTIALS`, else sends return `'Authentication Error!'` without
a request.

## Batch flow

`deliver_all(tokens, message, target = 'token')` (the target is the message field: `token` or `fid`) fetches the access token once, starts `min(concurrency, tokens.size)` threads that pop
indexes from a shared queue, each with its own `Connection`, and stores every `Result` at its index. A request-level
failure (authentication, transport, a payload error, quota or a server error left after retries) stops dispatching and is
exposed as `BatchResult#error`; untouched tokens are `pending_tokens`.

## Decisions

* **`invalid_token?` is conservative.** It is true only for `UNREGISTERED` and the malformed-token error on `token`/`fid`
  targets. Callers delete device tokens on it, so payload, quota and authentication errors must never match.
* **No locks around network I/O.** The token cache mutex guards only Hash reads and writes; two concurrent misses may both
  exchange a token, which is harmless and avoids head-of-line blocking.
* **Errors are values where FCM answers.** Only authentication and transport failures raise, so batch code cannot lose
  per-token outcomes to an exception.
* **Secrets stay in `Credentials`.** Parse failures raise fixed messages after the `rescue` block (no `cause`).
* **Capability differences are data, not version checks** (see CONTRIBUTING.md, "Compatibility points").
* **Legacy facade maps, it does not emulate.** Per-token errors stay inside a "success" like 1.x, but anything that could
  be mistaken for "prune this token" is reported under its own name (payload errors are `InvalidParameters`).
* **One transport layer.** The facade has no HTTP code of its own: it calls the modern `Client`.
* **Notices are `Kernel#warn` lines.** Deprecations only while Ruby's deprecation warnings are on; operational notices
  always, once per process each.

## Tests

`test/support/` provides an in-process HTTPS server and a Google emulator that verifies the JWT signature with the real
public key, so the whole request path (TLS, OAuth, retries, threads) runs for real with no stubs.
