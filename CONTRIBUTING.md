# Contributing

## How to contribute

* Questions and ideas: ask in [Discussions](https://github.com/0xV8/Notify-fcm/discussions).
* Bugs: open an issue with the [bug report form](https://github.com/0xV8/Notify-fcm/issues/new?template=bug_report.yml); feature ideas have a
  [feature request form](https://github.com/0xV8/Notify-fcm/issues/new?template=feature_request.yml).
* Vulnerabilities: report them privately as described in [SECURITY.md](SECURITY.md), never in a public issue.
* First time here? Look for issues labelled
  [`good first issue`](https://github.com/0xV8/Notify-fcm/labels/good%20first%20issue) or [`help wanted`](https://github.com/0xV8/Notify-fcm/labels/help%20wanted).
* The flow: fork the repository, create a branch, make the change together with its tests, open a pull request,
  and make sure CI is green.
* Everyone taking part follows the [code of conduct](.github/CODE_OF_CONDUCT.md).

## Setup

```sh
git clone https://github.com/0xV8/Notify-fcm && cd Notify-fcm
bundle install            # development gems only: rake, minitest, simplecov (Ruby >= 2.5)
```

The unit suite needs no gems: `ruby -Ilib -Itest test/all.rb` works on any supported Ruby (2.0 to 4.0).

## Commands

| Command | What it does |
|---|---|
| `ruby -Ilib -Itest test/all.rb` or `rake` | whole unit suite |
| `COVERAGE=1 bundle exec ruby -Ilib -Itest test/all.rb` or `rake coverage` | suite plus the 100% line and branch gate (Ruby 4.0) |
| `WARNINGS_GATE=1 ruby -w -Ilib -Itest test/all.rb` | fails on any Ruby warning that comes from `lib/` |
| `rake package_smoke` | builds the gem, installs it into an empty directory and sends through it |
| `NOTIFY_FCM_LIVE=1 rake live` | opt-in checks against Google's real endpoints (no credentials) |
| `bench/run.sh throughput\|deliver [LATENCY_MS [LIB_DIR]]` | benchmarks against the emulator in its own process (not packaged, not in CI) |

## Rules

* Real implementations only: tests run against in-process servers at the network boundary (`test/support/test_server.rb`,
  `google_emulator.rb`); never stub or monkey-patch the gem's own classes. Keys and certificates are generated at runtime.
* Every change ships with tests. Gates: 100% line and branch coverage with no exclusions (`grep -rn nocov lib` is empty),
  warnings gate, package smoke, and a named regression test per audit finding.
* Lib code must run on Ruby 2.0: no `&.`, `<<~`, `match?`, `sum`, `Hash#compact`/`dig`/`transform_*`, required keyword
  arguments, `rescue` directly in `do...end` blocks and so on (`test/lib_style_test.rb` has the list and
  checks it). IDs such as `NF-13` or `CC-63` in comments and test names are requirement numbers.
* A public method that takes a Hash positional argument must not also take keyword arguments (Ruby 2.x turns the trailing
  Hash into keywords). `deliver` and `deliver_all` take no keyword arguments.
* No version-conditional `if`/`case`/ternary in `lib/`; capability differences are data-driven (below).

## Compatibility points

Every place where Ruby versions differ, and how the code handles it without testing `RUBY_VERSION`:

1. `Net::HTTP` timeouts: `Connection::TIMEOUT_SETTERS` keeps only the setters `Net::HTTP.method_defined?` reports
   (`write_timeout=` exists from Ruby 2.6).
2. Truncated bodies: `Net::HTTP` ignores EOF by default (`ignore_eof` is true), so a body that ends before
   `Content-Length` can look complete on any Ruby; `Connection` compares the received size itself (skipped for encoded
   bodies) and raises `TransportError`.
3. `ruby2_keywords` on `NOTIFY_FCM#send`: `respond_to?(:ruby2_keywords, true) && ruby2_keywords(:send)` (Ruby 2.7+).
4. PKCS#8 keys: `OpenSSL::PKey::RSA.new(pem, '')` loads PKCS#8 and PKCS#1 on every OpenSSL; the tests build PKCS#8 with
   `OpenSSL::ASN1` because `private_to_pem` needs openssl 3.
5. Exception causes (Ruby 2.1+): errors raised for parse failures are raised after the `rescue` block, so no `cause`
   can carry secret text.
6. Test framework: `test/test_helper.rb` defines `Minitest::Test` on minitest 4.x (Ruby 2.0, 2.1) and uses `assert_nil`
   (minitest 6 removed `assert_equal nil`).
7. Keyword arguments: only `Client.new` has them, all optional (Ruby 2.0 has no required keywords).
8. `require 'thread'` in `lib/notify_fcm.rb`: `Queue`, `Mutex` and `ConditionVariable` are not preloaded on old Rubies
   started with `--disable-gems` (checked by a subprocess test).
9. `Connection#close` rescues `IOError`/`SystemCallError`/`OpenSSL::SSL::SSLError` from `Net::HTTP#finish` with an empty
   body (best effort). No test reaches it: `finish` did not raise after the socket was closed behind its back on Ruby 2.0,
   2.1, 2.5 or 4.0 (checked), so it is defensive only and has no line to cover.
10. Access tokens are validated against RFC 6750 `b64token` because Net::HTTP before Ruby 2.3 accepts CR/LF in header values.
11. SimpleCov runs on Ruby 4.0 only (`Gemfile`, CI job `coverage`); the warnings gate runs in every CI test job on Ruby 2.4 to 4.0
    (Ruby 2.4 to 2.6 reject `-W:deprecated`; `-w` also enables deprecation warnings on 2.7.2 and later).
12. `cgi` (CC-63): `NotifyFcm::CGI_FEATURES` picks `cgi` or `cgi/escape` by whether `cgi/core.rb` is on `$LOAD_PATH`
    (Ruby 4.0 ships only the `cgi/escape` part, and requiring `cgi` there warns under `-w`); a hash lookup, no branch.
13. Deprecation warnings (NF-88): `Deprecation.enabled?` reads `Warning[:deprecated]` where `Warning.respond_to?(:[])`
    (the `Warning` module itself is missing before Ruby 2.4, hence `defined?(::Warning)`), else `$VERBOSE`.
14. `Connection::KEEP_ALIVE_SETTERS` keeps `keep_alive_timeout=` only where `Net::HTTP.method_defined?` reports it, and the
    proxy arguments of `Net::HTTP.new` are data (`[]`, `[nil]` or host, port, user, password), so no version test is needed.
15. Fork safety (NF-55): the pool compares `Process.pid` with the owner's; the connection tests use a real `fork`, and the
    pool test injects the process id so that the code path is covered in-process (code that runs in a child does not count).

## Release steps

1. Update `lib/notify_fcm/version.rb` and `docs/releases/CHANGELOG.md`.
2. Run all gates above on Ruby 4.0 and the unit suite plus package smoke on the CI matrix (2.0 to 4.0).
3. `gem build notify_fcm.gemspec`, tag `vX.Y.Z`, `gem push` with MFA.
