# Compatibility audit: 1.0.1 → 2.0.0 (2026-12-09)

**Requirement (owner):** code written for notify_fcm 1.x must keep running unchanged on 2.0, the old way but on the new API (contract CC-60).

**Method:** the 1.x usage was run verbatim against the 2.0 facade and the local Google emulator, with a service-account file in place of the server key. The 1.x code is `git show origin/master:lib/notify_fcm.rb`.

**Classes:**
- UNAVOIDABLE: Google removed the capability.
- SECURITY: a deliberate fix.
- BUGFIX: it never worked in 1.x.
- AVOIDABLE: we can match 1.x.

| 1.x behaviour | 2.0 before phase 2 | Class | Resolution (contract) |
|---|---|---|---|
| `NOTIFY_FCM.new(key)`, `new("API-KEY")` and `new(nil)` never raised | raised in `new` | UNAVOIDABLE (server keys are dead); raising early is AVOIDABLE | `new` never raises. With `GOOGLE_APPLICATION_CREDENTIALS` set, old code runs unchanged; without it, sends return `'Authentication Error!'`, and a nil key raises `'Api Key not Found'` at send (NF-80, NF-82) |
| An empty or invalid element in the token list: the others were still delivered | `ArgumentError`, nothing sent | AVOIDABLE | the bad element gets `InvalidRegistration`; the rest are sent (NF-82) |
| Any `priority` value accepted | `ArgumentError` | AVOIDABLE | unknown values are ignored, with a notice (NF-83) |
| Subclasses override `message_body` / `build_body`; public helpers `build_body`, `message_body`, `response_builder`, `parse_response` | overrides ignored; helpers removed | AVOIDABLE | helpers restored; the 1.x pipeline runs with only the transport replaced (NF-87) |
| Options `:open_timeout`, `:read_timeout`, `:http_proxy*`, `:ssl_ca_file`; HTTParty class-level configuration | ignored; `NoMethodError` | AVOIDABLE | mapped and honoured; class-level configuration accepted (NF-80, NF-89) |
| `multicast_id` was an Integer; every error was a 1.x error name | nil; `QUOTA_EXCEEDED` passed through verbatim | AVOIDABLE | `multicast_id` is a generated Integer; every code maps to a 1.x name (NF-84) |
| No retries and 60 s timeouts; nothing printed to stderr | 2 retries and 5/15 s timeouts; deprecation line on stderr | AVOIDABLE | the facade defaults to 60 s and `max_retries: 0`; deprecation notices only when Ruby's deprecation warnings are on (NF-80, NF-88) |
| A `color` in a form other than `#rrggbb` was accepted | v1 rejects the send | AVOIDABLE | such a colour is dropped, with a notice (NF-83) |
| Wrong-project credentials: per-token `MismatchSenderId` | `failed` with a MismatchSenderId text | AVOIDABLE, kept | stops callers from deleting every token (NF-85) |
| `canonical_ids` and `registration_id` updates; one multicast request | `canonical_ids` always 0; one request per token; needs egress to oauth2.googleapis.com and a synced clock | UNAVOIDABLE | documented (CC-62); concurrency 32 keeps large sends fast (NF-50) |
| `verify: false`, `debug_output`, server key visible in `inspect` | ignored; redacted | SECURITY | documented |
| `send(:symbol)` hijacked; `{}` for unmapped statuses; `JSON::ParserError` on non-JSON bodies; `headers:` replaced `Authorization`; `vibrate` and `priority` had no effect | fixed | BUGFIX | none needed |
| `send("token")` produced a failed request | `NoMethodError` | BUGFIX | a String that is not a method name is sent as one token (NF-86) |
| A subclass's `build_body` with `dry_run: true`: FCM only validated, nothing reached a device | sent for real | AVOIDABLE (found in review) | a dry run again (`validate_only`) with the legacy dry-run result; `:validate_only`/`:dry_run` options (NF-80, NF-83, NF-84) |
| `to: '/topics/…'` or `condition:` from a subclass's `build_body` reached the topic or condition | sent as a token, or ignored | AVOIDABLE (found in review) | mapped to v1 `topic`/`condition`, legacy topic result shape (NF-83, NF-84) |
| Legacy notification keys from `message_body` overrides (`badge`, `tag`, `android_channel_id`, `subtitle`, `*_loc_key`, `*_loc_args`) | dropped silently | AVOIDABLE (found in review) | mapped to the v1 platform fields (NF-83) |
| `Timeout.timeout` around a send fired on time (the request ran in the caller's thread) | waited for the batch's worker threads | AVOIDABLE (found in review) | the workers are stopped when the caller is interrupted (NF-52) |
| A reserved `data` key: per-token `InvalidDataKey` | `InvalidMessageError` raised | AVOIDABLE (found in review) | per-token `InvalidDataKey` again (NF-83) |
| A `NOTIFY_FCM` object round-tripped through YAML (DelayedJob's `delay`) and Marshal (`Rails.cache`) | YAML loading failed (`allocator undefined for Proc`); Marshal raised `TypeError`; the YAML held the private key | AVOIDABLE (found in real-user check) | dumps hold 1.x's variables only and loading rebuilds the client; 1.x YAML dumps load too (NF-91) |
| A topic or condition send hit by a 5xx or 400 returned `{status: 'failed', ...}` | `{status: 'success', response: {'error' => ...}}` | AVOIDABLE (found in review) | 1.x's failed hashes again; 429 keeps `TopicsMessageRateExceeded` (NF-84) |
| The response object handed to `response_builder` answered `dig`, `to_h`, `each` from the parsed body (HTTParty) | a Struct answered them itself | AVOIDABLE (found in review) | a plain class delegating to the parsed body (NF-87) |
| Hash or Array `data` values with binary or non-UTF-8 text depended on the installed json: raised on Ruby 2.0–3.0, warned on 4.0 | the same | IMPROVED (not a break) | converted with the message's UTF-8 rule first: the same on every Ruby, nothing printed (NF-83) |
| 1.x declared no httparty version, so an app's HTTParty release decided the class-level configuration methods | only HTTParty 0.15's names were accepted | AVOIDABLE (found in review) | the names of every release from 0.15.0 to the latest (NF-89) |
| A subclass saw class-level settings that its parent gained after the subclass was defined (HTTParty's inheritance rule) | a copy taken when the subclass was defined | AVOIDABLE (found in review) | HTTParty's rule (NF-89) |
| `NOTIFY_FCM.get`, `.post` and HTTParty's other request methods sent raw HTTP requests | not provided (`NoMethodError`) | SECURITY | not adopted: providing them would need httparty; with a path, 1.x sent them to its `base_uri`, `https://fcm.googleapis.com/fcm`, and apps that used them, with a path or another URL, call HTTParty themselves (NF-89) |
| HTTParty's timeout setters raised `ArgumentError` for anything but an Integer or a Float (nil included); zero or a negative number was stored and made every send raise (`Net::ReadTimeout`, `Net::OpenTimeout` or `ArgumentError`, depending on the value and the Ruby), except a zero `open_timeout` on Ruby 2.0–2.2 and any `write_timeout`, with which sends went through | stored as given; `new` raised `ArgumentError` for anything but nil or a number greater than zero | AVOIDABLE (found in review) | a value that is not an Integer or a Float greater than zero is ignored with one notice, like the instance options in the next row (NF-80) |
| An instance option `:timeout`, `:open_timeout`, `:read_timeout` or `:write_timeout` that was not an Integer or a Float (for example a String from ENV or YAML) was ignored by HTTParty, and the send went through with Net::HTTP's defaults; a zero `:open_timeout` on Ruby 2.0–2.2, and a zero or negative `:write_timeout`, also let sends through | `new` raised `ArgumentError` | AVOIDABLE (found in review) | a value that is not an Integer or a Float greater than zero is ignored with one notice, and the other timeout options or the facade's 60 s defaults apply (NF-80) |
| HTTParty's configuration readers (`headers`, `default_params`, `default_cookies`, `format`, `base_uri` and the others) returned their current value, and `NOTIFY_FCM.default_options` held 1.x's `base_uri` (the legacy endpoint) | accepted and ignored with one notice per name, returning nil, and `default_options` holds only what the app set: 1.x code that chained on such a reader (for example `NOTIFY_FCM.headers.merge(...)`) raises `NoMethodError` | AVOIDABLE, not adopted | 2.0 ignores these settings, so a stored value would suggest an effect they do not have; NF-89 documents the nil |
| A 1.x subclass could use any variable or method name except 1.x's own (for example `attr_accessor :client, :dry_run`) | `@client`, `@dry_run` and `client` were the gem's, so such a subclass broke, and its dry run became a real send after a round trip; a subclass's own `image`, `data` or `click_action` was sent by `message_body` | AVOIDABLE (found in review) | the gem's private names, and the variables of the accessors it adds, start with `notify_fcm_`, and `message_body` reads `image`, `data` and `click_action` only from those variables (NF-87) |
| `require 'notify_fcm'` also loaded cgi | not loaded | AVOIDABLE | loaded again: the whole library where Ruby ships it, `cgi/escape` on Ruby 4.0, where requiring `cgi` warns (CC-63) |
| `require 'notify_fcm'` also loaded httparty (with multi_xml and mini_mime) | not loaded | SECURITY | not adopted: it would bring back a vulnerable dependency. Apps that call HTTParty must require it (CC-62, CC-63) |

## The environment-variable route (NF-80)
The reviewer assessed it and recommended adopting it, with these rules:
- it applies to nil, to legacy keys and to any String that is not credentials;
- only `type: service_account` files are accepted;
- one notice names the `client_email`, so a wrong identity is visible;
- the key itself is never used or logged.

A wrong-project file cannot deliver to the wrong app: FCM answers `SENDER_ID_MISMATCH`. The modern `NotifyFcm::Client` keeps raising `LegacyApiKeyError` for server keys.

## Upgrade notes (README, CC-62)
- **Credentials:** create a service-account key (Firebase console → Project settings → Service accounts) and set `GOOGLE_APPLICATION_CREDENTIALS` to it. The account needs the Firebase Cloud Messaging API Admin role, which the default `firebase-adminsdk` account has.
- **Network:** allow egress to `oauth2.googleapis.com` and `fcm.googleapis.com`, and keep the clock synced.
- **Dependencies:** require httparty yourself if your code calls it; 1.x loaded it for you.
- **Test stubs:** stubs of `https://fcm.googleapis.com/fcm/send` (WebMock or VCR) must be re-recorded against the v1 endpoint.
- **Removed options:** `verify: false` and `debug_output` are ignored; use `ca_file` for private CAs.
- **Differences:** `canonical_ids` is always 0, and `multicast_id` is generated by the gem.
