---
name: gem-releases-2026-12
description: Status of the notify_fcm 2.0.0 and easy_http_maker 1.0.0 releases (repos 0xV8/Notify-fcm and 0xV8/easy_http)
metadata:
  type: project
---

State on 2026-12-09:
- **Repos:**
  - `Notify-fcm/` in the working directory (GitHub 0xV8/Notify-fcm), branch release/v2.0.0;
  - `easy_http/` in the working directory (GitHub 0xV8/easy_http), branch release/v1.0.0.
  - Each has PR #1 open (see [[release-references]]).
  - The first round is green: CI on Ruby 2.0–4.0, 100% line and branch coverage, independent reviews with nothing open.
- **Release gate** (merge, tags v2.0.0/v1.0.0, GitHub releases, RubyGems publish): NOT approved yet. The owner asked for a second phase first.
- **Phase 2, in progress.** Binding requirements live in each repo's docs/contracts/ (phase-2 amendments). Its goals:
  - align notify_fcm with the live FCM v1 API, where Google deprecated `token` in favour of `fid`;
  - strict backward compatibility ([[upgrade-must-not-break-old-code]]);
  - speed: notify_fcm concurrency default 32 and connection reuse for `deliver`; opt-in `keep_alive` in easy_http_maker; CA store built once;
  - a repeated real-user check ([[real-user-acceptance-before-release]]).
- **Decisions:** Ruby 2.0–4.0; zero runtime dependencies; versions 2.0.0 and 1.0.0; live FCM checks are credential-free ([[fcm-live-checks-credential-free]]).
- **Publishing:**
  - Both gems are owned by RubyGems account `vipin`, which has MFA, so the owner runs `gem push` personally (one-time code).
  - The .gem files are built from clean exports of the tagged trees.
  - After publishing, install the gems from rubygems.org into an empty GEM_HOME and check them.

**How to apply:** resume from the phase-2 contract amendments. Do not merge, tag or publish without the owner's explicit approval at the gate.
