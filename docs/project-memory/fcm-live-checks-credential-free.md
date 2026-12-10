---
name: fcm-live-checks-credential-free
description: No Firebase service account is available; live FCM checks must work without credentials
metadata:
  type: project
---

The owner has no Firebase service account to test with (decision of 2026-12-09), so live checks of notify_fcm are credential-free:
- a fake service account against the real token endpoint must fail with `invalid_grant`;
- an invalid bearer token against real FCM must get a 401;
- authenticated sends are covered by the local Google emulator only.

**Why:** the owner chose this when asked at the start of the 2.0.0 work.

**How to apply:** do not ask for credentials again. If the owner later provides a service account, the strongest real check is a dry run (`validate_only: true`) to a topic, which reaches FCM without delivering anything. Related: [[gem-releases-2026-12]].
