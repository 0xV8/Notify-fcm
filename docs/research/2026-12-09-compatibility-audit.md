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
