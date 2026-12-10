# Real-user evaluation (2026-12-09)

The built gem `notify_fcm-2.0.0.gem`, from commit `8480cd6`, was installed the way a user installs it: with `gem install --local`, into the system Ruby 4.0.7 and into Ruby 2.0.0-p648 (Docker). It was then used from a directory outside the repository, following the README.

No Firebase credentials were available, so sends went to the real Google endpoints with credentials that must fail. Every script checked that the gem was loaded from its installed path.

| Scenario | Documented | Result |
|---|---|---|
| Quick start with a generated fake service account | `AuthenticationError`, no secrets | `AuthenticationError: OAuth token exchange failed: invalid_grant`. No key or JWT in the message, `inspect` or cause chain. PASS |
| Credentials as a path, Hash, JSON text or IO; a missing file; none; `token_provider` without `project_id` | accepted, or `ConfigurationError` | as documented. PASS |
| An invalid bearer token against real FCM: `deliver`, `deliver_all` and `validate_only` | one refresh, then `AuthenticationError` | as documented. `deliver_all` returns a BatchResult whose `error` is set. PASS |
| Legacy server keys of realistic shape (`AAAA…:APA91b…`, `AIza…`) | `LegacyApiKeyError` with the migration message | raised by `Client.new` and `NOTIFY_FCM.new`; the key is never echoed. PASS |
| Message validation: no target, two targets, non-String data, a bad topic, not a Hash | `InvalidMessageError` | as documented. PASS |
| `deliver_all` argument checks | `ArgumentError` / `InvalidMessageError` | as documented. PASS |
| `NOTIFY_FCM` facade | deprecation notice, 1.x return shape | as documented. PASS |
| Ruby 2.0.0-p648 (OpenSSL 1.0.2u) | same behaviour | same results. PASS |

**Verdict:** the gem works as documented. The gaps below are fixed in phase 2 (see the contract):
- **Legacy keys:** an `AAAA…:…` key of unusual length got a generic `ConfigurationError` instead of the migration message (NF-12).
- **README gaps** (CC-54):
  - the 401 behaviour was not named;
  - the facade's failure shapes were not documented;
  - nothing said to use `#original` on Ruby 2.0, where `Exception#cause` does not exist.

The stricter compatibility audit of the facade against 1.0.1 is in [2026-12-09-compatibility-audit.md](2026-12-09-compatibility-audit.md).
