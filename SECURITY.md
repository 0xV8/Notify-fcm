# Security policy

## Supported versions

| Version | Supported |
|---|---|
| 2.x | yes |
| 1.x | no (uses the removed legacy FCM API) |

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub security advisories:
<https://github.com/0xV8/Notify-fcm/security/advisories/new>. Do not open a public issue. You will get an
acknowledgement within a few days; please allow time for a fix and a release before disclosing.

## Security design notes

* **Zero runtime dependencies.** Only the Ruby standard library is loaded (`net/http`, `openssl`, `thread`, `json`, `uri`, `time`, `zlib`).
* **TLS.** Peer verification is always on; only `https` URLs are accepted for the FCM endpoint and the token endpoint;
  redirects are never followed. `ca_file:` replaces the system trust store with that file (for proxies and tests).
* **Credentials.** The private key lives only inside `NotifyFcm::Credentials`. Private key, signed assertion and access
  token never appear in `inspect`, exception messages or exception causes. A credentials file may name only Google's
  token endpoints, so a supplied file cannot make the gem send signed assertions to another host.
* **Access tokens** are cached in memory per process and invalidated when Google rejects them.
* **Limits.** Open, read and write timeouts; response bodies are capped at 1 MiB; retries are bounded.
* **Device tokens.** `Result#invalid_token?` is true only for errors that prove the token is unusable. Never delete tokens
  on other errors.
* **Supply chain.** The gemspec requires MFA for publishing (`rubygems_mfa_required`); CI pins every action by commit SHA
  and runs with read-only permissions.
