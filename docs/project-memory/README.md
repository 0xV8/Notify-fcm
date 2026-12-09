# Project memory

Notes kept between maintenance sessions, versioned with the code. They record the owner's decisions and the release status; the binding rules are in [the contract](../contracts/v2.0.0-contract.md).

- [upgrade-must-not-break-old-code.md](upgrade-must-not-break-old-code.md): Library upgrades must keep existing user code running unchanged (old interface on the new implementation); document anything required
- [real-user-acceptance-before-release.md](real-user-acceptance-before-release.md): Before releasing a library, install the built package into the system and use it like a real user, then evaluate
- [gem-releases-2026-12.md](gem-releases-2026-12.md): Status of the notify_fcm 2.0.0 and easy_http_maker 1.0.0 releases (repos 0xV8/Notify-fcm and 0xV8/easy_http)
- [fcm-live-checks-credential-free.md](fcm-live-checks-credential-free.md): No Firebase service account is available; live FCM checks must work without credentials
- [release-references.md](release-references.md): Links for the notify_fcm / easy_http_maker release work (PRs, gem pages, FCM API sources)
