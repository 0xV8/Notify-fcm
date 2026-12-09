# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).
Finding IDs (`NF-A*`) refer to [`docs/research/2026-12-09-audit.md`](../research/2026-12-09-audit.md); requirement IDs to
[`docs/contracts/v2.0.0-contract.md`](../contracts/v2.0.0-contract.md).

## [2.0.0] - 2026-12-09

Rewrite for the FCM HTTP v1 API. **Breaking:** server keys no longer work (Google removed the legacy API in June 2024).

### Added
- `NotifyFcm::Client` (`deliver`, `deliver_all`) for the HTTP v1 API with service-account OAuth, a process-wide token
  cache, retries with backoff and `Retry-After`, one automatic token refresh after a 401, concurrent batches over
  keep-alive connections, and structured `Result` / `BatchResult` objects (`invalid_token?` is the only safe signal to
  delete a device token).
- `token_provider:` to plug in any other source of access tokens.
- `NotifyFcm::Error` hierarchy; `LegacyApiKeyError` explains how to migrate from a server key.
- Opt-in live checks (`rake live`), package smoke test, 100% line and branch coverage gate, warnings gate, CI for
  Ruby 2.0 to 4.0.

### Changed
- `NOTIFY_FCM` is a deprecated facade on top of HTTP v1. `NOTIFY_FCM.new` takes a service account (path, JSON, Hash or IO)
  instead of a server key and prints a one-time deprecation notice. New accessors `image` and `click_action`; the method
  `deliver` is the new name of `send_notification`.
- The facade returns the 1.x result shape; payload errors are reported with their own name and never as
  `InvalidRegistration`; when nothing was delivered, at least one result is
  `SENDER_ID_MISMATCH` and every other result is a mismatch or an invalid token, the call is reported as failed, for any
  batch size (one token included).
- `priority` is sent as `android.priority` and `apns-priority` (it was ignored inside `notification`); `vibrate` is honoured;
  nil fields are omitted instead of being sent as `null`; a single String token is accepted; the `options` argument is accepted.
- Gem metadata points at `github.com/0xV8/Notify-fcm` over https; the gemspec is back in the repository.

### Removed
- The `httparty` code path and every dependency on it (NF-A2); the gem has no runtime dependencies.
- `NOTIFY_FCM#build_body`, `#message_body`, `#response_builder`, `#parse_response`.
- The `alias send send_notification` that replaced `Object#send` (NF-A8): `send` behaves as `Object#send` again unless
  its first argument is an Array (then it still sends, with a deprecation warning).
- Unused `cgi` require (NF-A12); `uri` is still required, it is used to validate endpoints.
- The HTTParty class methods of `NOTIFY_FCM` (`base_uri`, `headers`, `default_options`, `post`, `get`, ...). Replacements:
  `base_uri` -> `NOTIFY_FCM.new(credentials, endpoint: 'https://proxy.example')` (https only); `headers` / `default_options`:
  none (such options are ignored with a warning); `post` / `get`: none, use `NotifyFcm::Client`.

### Fixed
- NF-A1 requests used the removed legacy endpoint; NF-A8 `send` override; NF-A9 unexpected HTTP statuses were returned as
  `{}`; NF-A10 payload mapping, non-JSON bodies, single token; NF-A11 multicast replaced by one v1 message per token;
  NF-A13 README support statement and licence file name.
- Any non-String or invalid-encoding access token is an `AuthenticationError`; a stopped batch no longer refreshes the token
  or sends again, also when the stop arrives during the refresh; a worker dying with a non-StandardError exception is
  re-raised after every worker has exited; invalid UTF-8 in server text is replaced before it is parsed; batch tokens are
  checked as valid UTF-8 before anything is sent; a credentials path with a trailing newline is found.

### Security
- NF-A2: httparty CVE-2025-68696, CVE-2024-22049 and CVE-2013-1801 were reachable through the undeclared dependency.
- NF-A3: caller options could replace `Authorization` or disable TLS verification.
- NF-A4: the server key was visible in `inspect`.
- NF-A5: requests had no timeouts.
- NF-A6 and NF-A7: repo-jacking-prone package metadata and a missing gemspec.
- NF-24: access tokens could inject headers on Ruby 2.0 to 2.2.
- NF-13: secrets echoed by a server are filtered from messages.
- TLS verification is always on, https only, no redirects, 1 MiB response cap, and a credentials file may only name
  Google's token endpoints.

## [1.0.1] - 2017-09-29
- Packaging update of 1.0.0.

## [1.0.0] - 2017-05-17
- Bug fixes in response handling.

## [0.0.6] - 2017-02-08
- Bug fix.

## [0.0.5] - 2017-02-08
- README update.

## [0.0.4] - 2017-02-01
- FCM response handling fix.

## [0.0.3] - 2017-02-01
- README edits.

## [0.0.2] - 2017-02-01
- Initial gem structure.

## [0.0.1] - 2017-02-01
- First release: send notifications through the legacy FCM HTTP API with `NOTIFY_FCM`.

[2.0.0]: https://github.com/0xV8/Notify-fcm/releases/tag/v2.0.0
