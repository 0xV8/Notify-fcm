# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).
Finding IDs (`NF-A*`) refer to [`docs/research/2026-12-09-audit.md`](../research/2026-12-09-audit.md); requirement IDs to
[`docs/contracts/v2.0.0-contract.md`](../contracts/v2.0.0-contract.md).

## [2.0.0] - 2026-12-09

Rewrite for the FCM HTTP v1 API. **Breaking:** server keys no longer work (Google removed the legacy API in June 2024).

### Fixed (sixth review round)
- Every source that cannot be read (a Pathname or File that is missing, unreadable, a directory or closed, an IO whose
  `read` raises) is a `ConfigurationError` without a cause, in `Client.new` and `NOTIFY_FCM.new` (NF-10, NF-80).
  Subclasses of `NOTIFY_FCM` follow HTTParty's inheritance rule: a setting a parent gains later reaches the subclass on
  its next read, and `default_options=` exists (NF-89). The accepted-and-ignored class methods are those of every
  HTTParty release from 0.15.0 to 0.25.1 (33 releases), for example `resend_on_redirect` and `skip_decompression`;
  `NOTIFY_FCM.get`, `.post` and the other request methods are not provided. A File with a path and an object with
  `to_path` (Pathname, Tempfile) are dumped as the path even if the file is gone; a StringIO, a pipe and `$stdin`
  cannot be dumped (NF-91). `inspect` of a loaded object that has not built its client says so (NF-91). The TLS test
  servers set DH parameters, so the suite passes under `ruby -w` on Ruby 2.0 to 2.3 and test support adds no warnings of its own (CC-23); root-run permission
  tests change only what they created and drop supplementary groups (CC-71).

### Fixed (fifth review round)
- A credentials file that cannot be read is a `ConfigurationError` without a cause, at construction and at a lazy
  build; `inspect` never builds the client (NF-91). The class-level helpers of `NOTIFY_FCM` are prefixed, so a subclass
  can define `self.configure` (NF-87, CC-60). No warnings from lib on Ruby before 3.0; CI runs the suite under the
  warnings gate on Ruby 2.4 and later (CC-23). A leaf that opens a level when serialised counts towards the depth
  limit (NF-40). A stream whose
  `to_path` names no file cannot be dumped (NF-91; superseded above).

### Fixed (fourth review round)
- A message that refers back to a parent more than once is refused at once instead of taking exponential time; the
  copy stops at the first problem (NF-40). A request body of exactly 100 message levels is sent (NF-40). `NOTIFY_FCM`
  built from a `Pathname` or `File` can be dumped (as its path); only a stream without a path cannot (NF-91). Every
  instance variable and private method of `NOTIFY_FCM` starts with `notify_fcm_`, so subclasses that own `client`,
  `dry_run`, `transport` or `connect` keep working (NF-87, CC-60). Loading a dump never raises; the client is built on
  first use and a failed build fails that send only (NF-91).

### Fixed (second review round)
- `NOTIFY_FCM` survives YAML and Marshal round trips as in 1.x; the client is rebuilt on load (NF-91). The credentials
  are read once at `new`, so an IO, a deleted file or a changed Hash no longer break dry runs (NF-80). Request-level
  failures of topic and condition sends are 1.x's failed hashes (NF-84); the response stand-in answers `dig`, `to_h`,
  `each` and the rest of the parsed body (NF-87); Hash and Array `data` values follow the UTF-8 rule of messages
  (NF-83). The warnings gate works on Ruby 2.4 to 2.6 (CC-23).

### Fixed (review round)
- No `inspect` of a connection, token provider, session, pool or client shows a proxy password or an access token
  (NF-13). A caller's `Timeout` around `deliver_all` or a facade send fires on time: the workers are stopped and their
  connections closed first (NF-52). A proxy that answers CONNECT with 407 or 502 is a `TransportError` (NF-31). The
  access token is fetched before a pooled connection is taken (NF-55). A `ca_path` directory the process cannot list is
  a `ConfigurationError` (NF-56). A `GOOGLE_APPLICATION_CREDENTIALS` file without a usable `project_id` is unusable
  unless `:project_id` is given (NF-80).

### Added
- `NotifyFcm::Client` (`deliver`, `deliver_all`) for the HTTP v1 API with service-account OAuth, a process-wide token
  cache, retries with backoff and `Retry-After`, one automatic token refresh after a 401, concurrent batches over
  keep-alive connections, and structured `Result` / `BatchResult` objects (`invalid_token?` is the only safe signal to
  delete a device token).
- `token_provider:` to plug in any other source of access tokens.
- `NotifyFcm::Error` hierarchy; `LegacyApiKeyError` explains how to migrate from a server key.
- `deliver_all(tokens, message, target = 'token')`: `'fid'` sends to Firebase Installation IDs (NF-52).
- `proxy:` (nil, false or `http://[user:password@]host:port`, also for the token endpoint) and `ca_path:` (NF-50); one
  certificate store is built from `ca_file:`/`ca_path:` at construction (NF-56).
- `deliver` keeps up to `concurrency` idle keep-alive connections (30 s idle limit; closed on errors, timeouts and
  `Connection: close`; all idle ones closed after a `TransportError`; fork-safe) and `Client#close` (NF-55): a warm send
  costs 0.66 ms instead of 5.4 ms locally.
- Local checks that FCM would reject: `android.data` and `webpush.data` must be string maps, reserved top-level `data`
  keys (`from`, `message_type`, `google.*`, `gcm.notification.*`), `android` together with `androidV2` (NF-43, NF-44).
- Legacy facade, see CHANGELOG "Changed": 1.x's `build_body`, `message_body`, `response_builder` and `parse_response`
  are back, `NOTIFY_FCM.default_options` and HTTParty-style class configuration (NF-87, NF-89), the
  `GOOGLE_APPLICATION_CREDENTIALS` route (NF-80), `[notify_fcm] NOTICE:` lines (NF-88), `bench/` (not packaged).
- Facade (review round): `dry_run` in a `build_body` result and the `:validate_only`/`:dry_run` options are dry runs with
  the legacy dry-run answer (NF-80, NF-83, NF-84); `to`/`condition` send one message to a topic, token or condition;
  `ReservedDataKeyError < InvalidMessageError` is raised for a reserved top-level `data` key; every legacy notification key is mapped (`badge`, `tag`, `android_channel_id`, `subtitle`, `*_loc_key`, `*_loc_args`,
  an https `click_action` as the web push link); a reserved `data` key is a per-token `InvalidDataKey`; the facade
  closes its connections after every send. `android_v2.data`/`androidV2.data` are checked as string maps (NF-43).
- Opt-in live checks (`rake live`), package smoke test, 100% line and branch coverage gate, warnings gate, CI for
  Ruby 2.0 to 4.0.

### Changed
- Defaults: `concurrency` 32 (was 8, throughput grows linearly up to about 32 connections), `max_retries` 4 (was 2, the
  Admin SDK's default).
- `NOTIFY_FCM` is a deprecated facade on top of HTTP v1 that runs the 1.x pipeline with only the transport replaced.
  `NOTIFY_FCM.new` never raises because of credentials that a 1.x caller could pass (1.x never did): a server key, nil or any
  other String that is neither a path to a file nor JSON text falls back to the service account that `GOOGLE_APPLICATION_CREDENTIALS` names (one notice with its `client_email`), otherwise sends return
  `'Authentication Error!'` without network traffic and a nil key raises `ArgumentError('Api Key not Found')` at send. New
  accessors `image` and `click_action`; the method `deliver` is the new name of `send_notification`; options of 1.x
  (`:timeout`, `:open_timeout`, `:read_timeout`, `:http_proxy*`, `:ssl_ca_file`) are honoured with 1.x's defaults (60 s, no
  retries). The deprecation line prints only while Ruby's deprecation warnings are enabled.
- The facade returns the 1.x result shape: `multicast_id` is an Integer, every error is a 1.x name (payload errors are
  `InvalidParameters`, never `InvalidRegistration`), a list element that is not a usable token is `InvalidRegistration` while
  the others are sent, and an unknown `priority` or a `color` other than `#rrggbb` is dropped with a notice. When nothing was
  delivered, at least one result is `SENDER_ID_MISMATCH` and every other result is a mismatch or an invalid token, the call is
  reported as failed, for any batch size (one token included).
- `LegacyApiKeyError` is raised for every `AAAA…:…` shape and its message names both routes; `send(token)` with a String that
  is not a method name delivers to that token; `require 'notify_fcm'` loads `cgi` as 1.x did (`cgi/escape` on Ruby 4.0).
- `priority` is sent as `android.priority` and `apns-priority` (it was ignored inside `notification`); `vibrate` is honoured;
  nil fields are omitted instead of being sent as `null`; a single String token is accepted; the `options` argument is accepted.
- Gem metadata points at `github.com/0xV8/Notify-fcm` over https; the gemspec is back in the repository.

### Removed
- The `httparty` code path and every dependency on it (NF-A2); the gem has no runtime dependencies.
- The `alias send send_notification` that replaced `Object#send` (NF-A8): `send` behaves as `Object#send` again unless
  its first argument is an Array (then it still sends, with a deprecation warning).
- Unused `cgi` require (NF-A12); `uri` is still required, it is used to validate endpoints.
- HTTParty is not loaded. Its class-level configuration methods are still accepted (`default_options`, `default_timeout`,
  `http_proxy`, `ssl_ca_file`, ... work; `base_uri`, `headers`, `format`, ... are ignored with a notice), but `NOTIFY_FCM.post`
  and `.get` are gone: use `NotifyFcm::Client`. Code that calls HTTParty itself must require it.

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
