## What and why

<!-- What does this change do, and why is it needed? Link the issue it closes, for example "Closes #123". -->

## Checklist

- [ ] Tests for the change are in this same pull request.
- [ ] The full suite passes: `ruby -Ilib -Itest test/all.rb`.
- [ ] The coverage gate stays at 100% line and branch: `rake coverage` (Ruby 4.0).
- [ ] Code in `lib/` is Ruby 2.0-safe; see the [compatibility points](https://github.com/0xV8/Notify-fcm/blob/master/CONTRIBUTING.md#compatibility-points).
- [ ] No secrets (keys, tokens, credentials files) in code, tests, logs or screenshots.
- [ ] User-visible changes have an entry in [docs/releases/CHANGELOG.md](https://github.com/0xV8/Notify-fcm/blob/master/docs/releases/CHANGELOG.md).
