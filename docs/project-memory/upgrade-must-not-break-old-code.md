---
name: upgrade-must-not-break-old-code
description: Library upgrades must keep existing user code running unchanged (old interface on the new implementation); document anything required
metadata:
  type: feedback
---

When a library is modernised, existing users' production code must keep running exactly as before after the upgrade. That means the same entry points, arguments, return values and types, exception classes, defaults and side effects, implemented on the new API underneath.

Deviate only where:
- the old capability no longer exists upstream, or
- keeping it would be a real security hole.

In those cases, give the lowest-change path, ideally zero code change (for example, one environment variable). Every required action and every remaining difference goes into an "Upgrading" section of the README.

**Why:** the owner stated it on 2026-12-09 during the notify_fcm 2.0.0 / easy_http_maker 1.0.0 work: "user production code should not break and hamper due to update; everything should be running as per old way but in new api and methods", and "mention that which is required in the document".

**How to apply:**
- Keep legacy facades faithful to the old behaviour. Old public helpers and subclass overrides keep working, and old configuration methods are accepted.
- Fix only behaviour that never worked (crashes, no-ops).
- Run the old README examples verbatim in the test suite.
- Before release, audit every old-vs-new difference and classify it: unavoidable, security, bugfix or avoidable.
- Keep deprecation notices out of production logs unless Ruby's deprecation warnings are on.

Related: [[real-user-acceptance-before-release]], [[gem-releases-2026-12]].
