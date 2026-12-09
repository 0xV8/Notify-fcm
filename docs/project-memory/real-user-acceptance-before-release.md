---
name: real-user-acceptance-before-release
description: "Before releasing a library, install the built package into the system and use it like a real user, then evaluate"
metadata:
  type: feedback
---

Before a release, the owner wants the built package (not the repo checkout) installed into the system environment and exercised the way a real user would: follow the README examples as written, against real endpoints, and give an explicit verdict on whether it works perfectly. 100% test coverage alone is not accepted as proof.

**Why:** asked for on 2026-12-09 at the notify_fcm 2.0.0 / easy_http_maker 1.0.0 release gate, after the suite, coverage and CI were already green.

**How to apply:** add a real-user acceptance step between CI-green and the release gate. Install from the built artifact into the system and run README-driven scripts from a directory outside the repo; never load the code with -I. Have someone other than the author run it, and report PASS/FAIL per scenario. Re-run it on the final artifact after any later code change.

Related: [[upgrade-must-not-break-old-code]], [[gem-releases-2026-12]].
