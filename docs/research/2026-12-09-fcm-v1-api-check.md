# FCM HTTP v1 API check (2026-12-09)

notify_fcm 2.0.0 (branch `release/v2.0.0`) was checked against these sources:
- The live FCM v1 discovery document, revision 20261208: `https://fcm.googleapis.com/$discovery/rest?version=v1`.
- Firebase documentation:
  - the `projects.messages` and `ErrorCode` references;
  - error codes;
  - server auth;
  - [sending at scale](https://firebase.google.com/docs/cloud-messaging/scale-fcm).
- The reference implementation, [firebase-admin-python](https://github.com/firebase/firebase-admin-python) (master): `messaging.py`, `_messaging_utils.py`, `_retry.py` and `_utils.py`.

No finding showed the implementation to be wrong against the live API. The decisions below are binding through the phase-2 amendments of [the contract](../contracts/v2.0.0-contract.md).

## Findings and decisions

| ID | Severity | Finding | Decision |
|---|---|---|---|
| FR-1 | SHOULD | `Message.token`: "Deprecated: Use `fid` instead. During the transition period, this field also accepts a Firebase Installation ID (FID)." The Admin SDK's multicast takes `tokens` or `fids`. | Both targets stay supported. The README recommends `fid` for installation IDs, and `deliver_all` gets a `target` argument (`'token'` or `'fid'`) (NF-41, NF-52). |
| FR-2 | SHOULD | The sending-at-scale guide says to wait at least 10 s before retrying. The Admin SDK retries 500 and 503 four times, with 0.5 s exponential backoff. | Defaults follow the Admin SDK: `max_retries` 4, base 1.0 s with jitter. The README documents `retry_base_delay: 10` for high-volume senders (NF-50, CC-54). |
| FR-3 | SHOULD | The Admin SDK sends `x-goog-api-client` and `X-Firebase-Client` metrics headers. | Not adopted: they have no functional effect, and `User-Agent` already identifies the gem. |
| FR-4 | SHOULD | QUOTA_EXCEEDED: retry after at least one minute. The Admin SDK never retries 429. | Kept: a Result with `retry_after` of at least 60, plus `BatchResult#retry_tokens`. Documented (CC-54). |
| FR-5 | INFO | Only 429, 500 and 503 are documented as retryable; we also retry 502 and 504. | Kept, because gateway errors are transient. Documented. |
| FR-6 | SHOULD | Only UNREGISTERED is documented as "remove the token". Our INVALID_ARGUMENT rule matches FCM's message text. | Kept. The README calls it a heuristic (CC-54). |
| FR-7 | SHOULD | Reserved data keys: `from`, `message_type`, `google.*` and `gcm.notification.*`. `android.data` and `webpush.data` are string maps, like `data`. | Checked locally before sending (NF-43). |
| FR-8 | SHOULD | `androidV2` is the camelCase spelling of `android_v2`, and either one together with `android` is rejected. | Both spellings are checked (NF-44). |
| FR-9 | SHOULD | The Admin SDK uses HTTP/2 and up to 500 concurrent sends. | HTTP/2 would need a dependency: stdlib Net::HTTP is HTTP/1.1, and Ruby 2.0 must stay supported. Throughput comes instead from concurrency (default 32) and connection reuse (NF-50, NF-55). |
| FR-10 | SHOULD | FCM allots 600K quota tokens per minute. Ramp up gradually, and avoid the 2-minute windows around :00, :15, :30 and :45. | Documented (CC-54). |
| FR-11 | INFO | `projects.registrations.topicSubscriptions`: topic management moved to v1 in September 2026. | Out of scope: the gem does not manage subscriptions. |
| FR-12 | INFO | New fields: `notification.proxy`, `bypassProxyNotification`, `AndroidConfigV2.backgroundSync` and `remoteNotification`. | Passed through unchanged; no action. |
| FR-13 | INFO | The ErrorCode enum includes `THIRD_PARTY_PERMISSION_DENIED` (403). | It becomes an ordinary per-token Result. The legacy facade maps it to `InvalidApnsCredential` (NF-84). |

## Confirmed correct
- **Endpoint:** `POST v1/projects/{id}/messages:send` with `message` and `validate_only`.
- **Schema:** `fid` and `android_v2` exist in the live schema.
- **New fields pass through unchanged:** `direct_boot_ok`, `bandwidth_constrained_ok`, `restricted_satellite_ok`, `notification.proxy`, `apns.live_activity_token` and `webpush.fcm_options`. The message is deep-copied, never stripped.
- **Topics:** the topic pattern and the `/topics/` prefix stripping match the Admin SDK.
- **Auth:** OAuth scope `https://www.googleapis.com/auth/firebase.messaging`; token URI `https://oauth2.googleapis.com/token`.
- **Token errors:** UNREGISTERED is treated as an invalid token; SENDER_ID_MISMATCH and QUOTA_EXCEEDED are not.
- **Retries and refresh:** one refresh on a 401; Retry-After as delta-seconds or an HTTP-date; jittered exponential backoff for 500 and 503.

## Not verified
- The 4096-byte payload limit.
- The 5-topic condition limit.
- Per-device and per-topic rate limits.
- The Node and Go Admin SDKs.
- The Firebase release notes for 2024 and 2025: only the first part of the page was read.
