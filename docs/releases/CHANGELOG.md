# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).
Finding IDs (`NF-A*`) refer to [`docs/research/2026-12-09-audit.md`](../research/2026-12-09-audit.md); requirement IDs to
[`docs/contracts/v2.0.0-contract.md`](../contracts/v2.0.0-contract.md).

## [2.0.0] - 2026-12-09

Rewrite for the FCM HTTP v1 API. Google removed the legacy API in June 2024, so server keys can no longer authenticate.
Code written for 1.x keeps running unchanged once `GOOGLE_APPLICATION_CREDENTIALS` names a service-account key file;
that is the one required step (see "Upgrading from 1.x" in the README). `NOTIFY_FCM` is a deprecated facade on top of
the new `NotifyFcm::Client`.

### Added
- `NotifyFcm::Client` (`deliver`, `deliver_all`) for the HTTP v1 API: service-account OAuth with a process-wide token
  cache, retries with backoff and `Retry-After`, one automatic token refresh after a 401, concurrent batches over
  keep-alive connections, and structured `Result` / `BatchResult` objects (`invalid_token?` is the only safe signal to
  delete a device token). Defaults: `concurrency` 32, `max_retries` 4, open timeout 5 s, read and write timeouts 15 s
  (Net::HTTP has a write timeout from Ruby 2.6).
  `deliver_all(tokens, message, target = 'token')` also sends to Firebase Installation IDs with `'fid'`, checks every
  token before anything is sent, and a caller's `Timeout` around it fires on time: the workers are stopped and their
  connections closed first (NF-52).
- `token_provider:` to plug in any other source of access tokens; a token that is not a valid String is an
  `AuthenticationError`.
- The `NotifyFcm::Error` hierarchy. `LegacyApiKeyError` is raised when `NotifyFcm::Client` is given a server key (the
  `AAAA...:...` and `AIza...` shapes); its message names both ways to migrate.
- `proxy:` (nil, false or `http://[user:password@]host:port`, also used for the token endpoint); a proxy that answers
  CONNECT with 407 or 502 is a `TransportError` (NF-31). `ca_path:` for a certificate directory; one certificate store
  is built from `ca_file:`/`ca_path:` at construction, and a directory the process cannot list is a `ConfigurationError`
  (NF-50, NF-56).
- Keep-alive pooling: `deliver` keeps up to `concurrency` idle connections (30 s idle limit; closed on errors, timeouts
  and `Connection: close`; all idle ones closed after a `TransportError`; fork-safe) and `Client#close` (NF-55). A
  `deliver` on a warm connection takes 0.66 ms locally, against 5.4 ms with a new TLS connection.
- Local checks for what FCM would reject: `android.data`, `android_v2.data` and `webpush.data` must be string maps,
  reserved top-level `data` keys (`from`, `message_type`, `google.*`, `gcm.notification.*`) raise
  `ReservedDataKeyError < InvalidMessageError`, and `android` together with `androidV2` is refused (NF-43, NF-44).
  Message nesting is limited to 100 levels and processing time is linear in the size of the JSON produced (NF-40).
- Facade features: `to`/`condition` send one message to a topic, token or condition; `dry_run` in a `build_body` result
  and the `:validate_only`/`:dry_run` options are dry runs with the legacy dry-run answer (NF-80, NF-83, NF-84); every
  legacy notification key is mapped (`badge`, `tag`, `android_channel_id`, `subtitle`, `*_loc_key`, `*_loc_args`, an
  https `click_action` as the web push link); a reserved `data` key is a per-token `InvalidDataKey`; Hash and Array
  `data` values follow the UTF-8 rule of messages (NF-83); the accessors `image` and `click_action`; `deliver` as the
  new name of `send_notification`; `[notify_fcm] NOTICE:` lines for dropped or ignored input (NF-88).
- The `GOOGLE_APPLICATION_CREDENTIALS` route for `NOTIFY_FCM.new`: a server key, nil or any other String that is neither
  a path to a file nor JSON text falls back to the service account that the variable names (one notice with its
  `client_email`); otherwise sends return `'Authentication Error!'` without network traffic, and a nil key raises
  `ArgumentError('Api Key not Found')` at send (NF-80). `NOTIFY_FCM.new` never raises because of credentials that a 1.x
  caller could pass. The credentials are read once, by `new`; later changes to the file, IO or Hash do not affect the
  object. Every source that cannot be read (a Pathname or File that is missing, unreadable, a directory or closed, an IO
  whose `read` raises) is a `ConfigurationError` without a cause, at construction and at a lazy build (NF-10, NF-80). A
  `GOOGLE_APPLICATION_CREDENTIALS` file without a usable `project_id` is unusable unless `:project_id` is given.
- Development: opt-in live checks against Google (`rake live`), a package smoke test, 100% line and branch coverage, a
  gate on warnings from the gem's own code, CI on Ruby 2.0 to 4.0, and benchmarks in `bench/` (not packaged).

### Changed
- `NOTIFY_FCM` runs on `NotifyFcm::Client` without HTTParty and keeps 1.x's behaviour:
  - The 1.x pipeline runs with only the transport replaced: `build_body`, `message_body`, `response_builder` and
    `parse_response` can be overridden by subclasses as before. Every private method and instance variable that the
    facade adds to 1.x's, and every private class method, starts with `notify_fcm_` (NF-87, CC-60). The public methods
    it adds are `deliver`, `inspect`, the YAML and Marshal hooks, and the accessors `image`, `data` and `click_action`,
    whose values `message_body` sends unless they are nil; a 1.x subclass's own methods or variables of those names are
    not sent unless its own `message_body` or `build_body` sends them. The response stand-in answers `dig`, `to_h`,
    `each` and the rest of the parsed body (NF-87).
  - YAML and Marshal round trips work, and dumps written by 1.x load and send. The client is rebuilt on first use
    after a load, loading never raises, and a failed build fails that send only. A File with a path and an object with
    `to_path` (Pathname, Tempfile) are dumped as the path even if the file is gone; a StringIO, a pipe and `$stdin`
    cannot be dumped. `inspect` never builds the client and says so for a loaded object that has not built it (NF-91).
  - HTTParty-style class configuration works without HTTParty: `default_options`, `default_options=`, `default_timeout`,
    `http_proxy` (no arguments clears the proxy), `ssl_ca_file` and the other honoured settings (nine names), and
    setters return the value set. The names are those that any HTTParty release from 0.15.0 to 0.25.1 (33 releases)
    defines (NF-87, NF-89).
  - Inheritance follows HTTParty: a subclass starts from a copy of its parent's options, and a setting the parent gains
    later reaches the subclass on its next read unless the subclass set its own. A `dup` or `clone` of the class shares
    its options Hash (NF-89).
  - The options `:timeout`, `:open_timeout`, `:read_timeout`, `:http_proxy*` and `:ssl_ca_file` are honoured with 1.x's
    defaults (60 s, no retries). A timeout that is not an Integer or a Float greater than zero, such as a String from
    `ENV`, is ignored with one notice, and `:timeout` or the default applies (NF-80). `require 'notify_fcm'` loads `cgi`
    (`cgi/escape` on Ruby 4.0).
- HTTParty's 27 other class settings (`headers`, `base_uri`, `format` and the rest) are accepted and ignored with one
  notice per name and return nil, also when called to read a value, and `NOTIFY_FCM.default_options` holds only what
  the app set (1.x's held the legacy `base_uri`). Code that chains on them, such as `NOTIFY_FCM.headers.merge(...)`,
  raises `NoMethodError` (NF-89).
- A timeout of zero or less is ignored with a notice and the default applies; with 1.x most such values made every
  send fail.
- `NOTIFY_FCM` is deprecated; the deprecation line prints only while Ruby's deprecation warnings are enabled. It closes
  its connections after every send.
- The facade returns the 1.x result shape: `multicast_id` is an Integer (generated by the gem) and `canonical_ids` is
  always 0, every error is a 1.x name (payload errors are `InvalidParameters`, never `InvalidRegistration`), and a list
  element that is not a usable token is `InvalidRegistration` while the others are sent. When nothing was delivered, at
  least one result is `SENDER_ID_MISMATCH` and every other result is a mismatch or an invalid token, the call is
  reported as failed, for any batch size (one token included). Request-level failures of topic and condition sends are
  1.x's failed hashes (NF-84). One request is sent per token (up to 32 at a time) instead of one multicast request.
- `priority` is sent as `android.priority` and `apns-priority` (1.x ignored it inside `notification`), `vibrate` is
  honoured, nil fields are omitted instead of being sent as `null`, and a single String token is accepted. An unknown
  `priority` or a `color` other than `#rrggbb` is dropped with a notice.
- `send(token)` with a String that is not a method name delivers to that token.
- Gem metadata points at `github.com/0xV8/Notify-fcm` over https; the gemspec is in the repository.

### Deprecated
- `NOTIFY_FCM` and `send_notification`: use `NotifyFcm::Client#deliver` and `#deliver_all`. `send` with an Array, or a
  String that is not a method name, as its first argument still sends, with a deprecation warning.

### Removed
- The `httparty` code path and every dependency on it (NF-A2); the gem has no runtime dependencies. HTTParty is not
  loaded: code that calls HTTParty itself must require it.
- `NOTIFY_FCM.get`, `.post` and HTTParty's other request methods (13 in all) are not provided. With a path they went
  to 1.x's `base_uri`, `https://fcm.googleapis.com/fcm`; code that used them, with a path or another URL, should call
  HTTParty itself.
- The `alias send send_notification` that replaced `Object#send` (NF-A8): `send` behaves as `Object#send` unless its
  first argument is an Array or a String that is not a method name.
- `verify: false` and `debug_output` are ignored (TLS verification is always on); use `ca_file` for a private CA.

### Fixed
- NF-A1 requests used the removed legacy endpoint; NF-A8 `send` override; NF-A9 unexpected HTTP statuses were returned
  as `{}`; NF-A10 payload mapping, non-JSON bodies, single token; NF-A11 multicast replaced by one v1 message per token;
  NF-A13 README support statement and licence file name.

### Security
- NF-A2: httparty CVE-2025-68696, CVE-2024-22049 and CVE-2013-1801 were reachable through the undeclared dependency.
- NF-A3: caller options could replace `Authorization` or disable TLS verification.
- NF-A4: the server key was visible in `inspect`; no `inspect` of a connection, token provider, session, pool or client
  shows a proxy password or an access token (NF-13).
- NF-A5: 1.x set no timeouts of its own, so Net::HTTP's applied (60 s reads, and no limit on opening a connection
  before Ruby 2.3); the facade sets its 60 s timeouts explicitly.
- NF-A6 and NF-A7: repo-jacking-prone package metadata and a missing gemspec.
- NF-24: every access token must match RFC 6750's token syntax, so a token cannot inject headers (Ruby 2.0 to 2.2 do not
  check header values).
- NF-13: secrets a server echoes are replaced with `[FILTERED]`: the signed assertion and the access token in exception
  messages, and the access token in every `Result` field (`raw`, `error_message` and the rest), also when the server
  escaped it in its JSON.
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
