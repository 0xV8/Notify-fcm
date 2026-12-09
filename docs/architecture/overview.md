# Architecture overview

notify_fcm 2.0 is a small layered library with no runtime dependencies. Requirements are in
[the contract](../contracts/v2.0.0-contract.md); this page explains how the parts fit.

## Components (`lib/notify_fcm/`)

| Layer | File | Responsibility |
|---|---|---|
| Facade | `legacy.rb` | deprecated `NOTIFY_FCM` (1.x API and result shape) on top of `Client` |
| API | `client.rb` | `Client#deliver` / `#deliver_all`, `RetryPolicy`, batch workers, 401 refresh |
| Domain | `message.rb`, `result.rb` | validated message copy; `Result` / `BatchResult` and `invalid_token?` |
| Auth | `credentials.rb`, `jwt.rb`, `token_provider.rb`, `token_cache.rb` | service account, RS256 assertion, token exchange, process-wide cache |
| Transport | `connection.rb` | one keep-alive HTTPS connection (`Net::HTTP`), timeouts, body cap, error translation |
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

## Batch flow

`deliver_all(tokens, message)` fetches the access token once, starts `min(concurrency, tokens.size)` threads that pop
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
  be mistaken for "prune this token" is reported under its own name.

## Tests

`test/support/` provides an in-process HTTPS server and a Google emulator that verifies the JWT signature with the real
public key, so the whole request path (TLS, OAuth, retries, threads) runs for real with no stubs.
