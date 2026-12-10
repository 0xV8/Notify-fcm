---
name: gem-releases-2026-12
description: Status of the notify_fcm 2.0.0 and easy_http_maker 1.0.0 releases (repos 0xV8/Notify-fcm and 0xV8/easy_http)
metadata:
  type: project
---

State on 2026-12-10:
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
- **Phase-2 progress (2026-12-10):**
  - easy_http_maker: done. Independent review and the real-user evaluation passed, and the full Ruby 2.0–4.0 matrix
    (with the warnings gate on 2.4+ and `ruby -w` on 2.0–2.3) is green; its commits are on release/v1.0.0.
  - notify_fcm: commits 3783d01 (phase-2 code), 4b6ad77 (2.0.0 release notes relative to 1.0.1, README,
    contract and audit corrections) and cbfc34e on release/v2.0.0. cbfc34e: Results filter an
    echoed access token, escaped ones too (NF-13); Strings parsed from server text are made valid UTF-8 (NF-31);
    a timeout that is not an Integer or a Float greater than zero is ignored with a notice instead of raising, so
    1.x code that sent keeps sending (NF-80); image/data/click_action keep prefixed variables, so a 1.x
    subclass's own accessors are sent only by its own message_body/build_body, and the readers do not warn
    (NF-87). Review rounds 16-18 closed it with no findings left; 421 tests, 100% of lines (1248) and branches
    (439) on 4.0.7, and `ruby -w` clean on 2.0.
  - The real-user evaluation, re-run on cbfc34e by an independent tester, passed with no FAIL on Ruby 4.0.7, 2.0,
    2.4 and 3.3 (docs/research/2026-12-10-real-user-evaluation.md); objects per message +7%, CPU unchanged.
  - Next: with both branches on GitHub, wait for CI on 2.0-4.0, put the final counts in both PR descriptions,
    then ask the owner for the gate.
- **Decisions:** Ruby 2.0–4.0; zero runtime dependencies; versions 2.0.0 and 1.0.0; live FCM checks are credential-free ([[fcm-live-checks-credential-free]]).
- **Publishing:**
  - Both gems are owned by RubyGems account `vipin`, which has MFA, so the owner runs `gem push` personally (one-time code).
  - The .gem files are built from clean exports of the tagged trees.
  - After publishing, install the gems from rubygems.org into an empty GEM_HOME and check them.
- **Commit (owner, 2026-12-10):** commit everything to git once all phase-2 tasks are complete and verified (fix rounds, re-reviews, full matrix, rebuilt gems, real-user check), and push to the release branches. Merge, tags and publishing still wait for the gate approval.

**How to apply:** resume from the phase-2 contract amendments. Do not merge, tag or publish without the owner's explicit approval at the gate.
