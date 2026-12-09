# notify_fcm

Send push notifications to Android, iOS and web clients through the **Firebase Cloud Messaging HTTP v1 API**.

* No runtime dependencies: only the Ruby standard library (`net/http`, `openssl`, `json`).
* Service-account (OAuth 2.0) authentication with a shared, thread-safe token cache.
* Bounded retries with exponential backoff, `Retry-After` support and one automatic access-token refresh.
* Concurrent batches over keep-alive connections, with structured per-token results.
* The deprecated `NOTIFY_FCM` class of notify_fcm 1.x keeps working on top of HTTP v1 (see [Legacy usage](#legacy-usage)).

> **Version 2.0 is a rewrite.** Google shut down the legacy FCM API (`/fcm/send`, server keys) in June 2024, so notify_fcm 1.x
> can no longer deliver anything. If you used a server key, follow the [migration guide](#migrating-from-a-server-key-to-a-service-account).

## Installation

```ruby
gem 'notify_fcm', '~> 2.0'
```

or `gem install notify_fcm`.

## Quick start

```ruby
require 'notify_fcm'

fcm = NotifyFcm::Client.new(credentials: '/path/to/service-account.json')

result = fcm.deliver(
  'token' => device_token,
  'notification' => { 'title' => 'Hello', 'body' => 'From notify_fcm' },
  'data' => { 'order_id' => '1234' }
)

if result.success?
  puts result.message_id
elsif result.invalid_token?
  # FCM says this token is unusable (UNREGISTERED or malformed): delete it.
  Device.where(token: result.token).delete_all
else
  warn "#{result.error_code}: #{result.error_message}"
end
```

The message is an [FCM v1 `Message`](https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages#Message)
Hash (String or Symbol keys, nested). Your Hash is copied, never modified.

### Credentials

`credentials:` accepts a path to the service-account JSON file, the JSON text, a Hash, an IO, or nothing (then
`ENV['GOOGLE_APPLICATION_CREDENTIALS']` is used). `project_id` is read from the file unless you pass `project_id:`.
Other token sources plug in through `token_provider:`, any object that responds to `call` and returns an access token
(`project_id:` is then required):

```ruby
NotifyFcm::Client.new(token_provider: -> { my_vault.fetch_access_token }, project_id: 'my-project')
```

## API summary

| Call | Returns |
|---|---|
| `NotifyFcm::Client.new(credentials:, project_id:, token_provider:, token_uri:, validate_only:, concurrency:, open_timeout:, read_timeout:, write_timeout:, max_retries:, retry_base_delay:, max_retry_delay:, ca_file:, endpoint:)` | client (thread-safe, share it) |
| `client.deliver(message)` | `NotifyFcm::Result` |
| `client.deliver_all(tokens, message)` | `NotifyFcm::BatchResult` |

* `deliver` needs exactly one of `token`, `fid`, `topic` or `condition` in the message.
* `deliver_all(tokens, message)` takes an Array of device tokens and a message without a target.
* A dry run is a client created with `validate_only: true`.
* Every FCM response is returned as a `Result`; only `AuthenticationError` and `TransportError` (after the retries) are raised.

`Result`: `success?`, `status`, `name`, `message_id`, `error_code`, `error_status`, `error_message`, `retryable?`,
`retry_after`, `invalid_token?`, `token`, `raw`.

`invalid_token?` is the only safe signal to delete a device token. It is true only for `UNREGISTERED` and for the
"not a valid FCM registration token" error; payload errors, quota errors and authentication errors never set it.

`BatchResult`: `results` (same order as `tokens`, `nil` = not attempted), `pending_tokens`, `retry_tokens` (pending plus
retryable results), `error`, `complete?`,
`success?`, `success_count`, `failure_count`, `invalid_tokens`.

```ruby
batch = fcm.deliver_all(tokens, 'notification' => { 'title' => 'Hi' })
Device.where(token: batch.invalid_tokens).delete_all
retry_later(batch.retry_tokens) unless batch.success?   # pending + retryable tokens; batch.error says why it stopped
```

A batch stops dispatching when a request-level failure occurs (authentication, transport, a payload error, quota or a
server error that survived the retries) because the same failure would hit every remaining token.

Errors: `NotifyFcm::Error` (`#original`: the underlying exception) with `ConfigurationError` (`LegacyApiKeyError`), `InvalidMessageError`,
`AuthenticationError`, `TransportError` and `RequestError`. `TransportError#status` is the HTTP status when the response
status line had been read before the failure (otherwise nil) and belongs to whichever endpoint failed: a cut-off 200 from the
token endpoint reaches a `deliver` caller as a `TransportError` with status 200 although nothing was sent to FCM. A lost 200
body from FCM itself is returned as a successful `Result`, never retried.

### Throughput and `concurrency:`

FCM HTTP v1 sends one message per request. `deliver_all` runs up to `concurrency:` (default 8) worker threads, each with its own
keep-alive connection, and fetches the access token once. Raise it for large fan-outs and watch your project's quota;
`QUOTA_EXCEEDED` responses are never retried automatically; they are returned with `retry_after` set to at least 60 seconds
(FCM asks for a minute), also when the response has no `Retry-After` header.
For many recipients consider a topic or condition message instead.

## Legacy usage

```ruby
fcm = NOTIFY_FCM.new('/path/to/service-account.json')   # prints a one-time deprecation notice
fcm.title = 'My Title'
fcm.body  = 'My Body'
fcm.color = '#000000'
fcm.sound = 'default'
fcm.priority = 'high'          # 'high'/'normal' (also :high, 10, 5)
fcm.data = { 'order_id' => 1234 }

response = fcm.deliver(['token-1', 'token-2'])          # fcm.send([...]) still works and warns
# => { status: 'success', response: { 'success' => 1, 'failure' => 1, 'results' => [{ 'message_id' => '...' }, { 'error' => 'NotRegistered' }], ... } }
```

The facade maps the 1.x fields onto HTTP v1 and returns the 1.x result shape. Unsupported 1.x options (`:headers`,
`:verify`, ...) are ignored with a warning; `:timeout`, `:project_id`, `:concurrency`, `:endpoint`, `:token_uri` and
`:ca_file` are honoured. `send` is `Object#send` again unless its first argument is an Array. The 1.x methods
`build_body`, `message_body`, `response_builder` and `parse_response` were removed. The facade will be removed in 3.0.

## Migrating from a server key to a service account

1. Firebase console > **Project settings** > **Service accounts** > **Generate new private key**. Store the JSON file as a secret
   (never commit it). The account needs the *Firebase Cloud Messaging API Admin* role (or `cloudmessaging.messages.create`).
2. Drop-in step: keep your code and swap only the credentials. The facade keeps the 1.x accessors and `send`/`deliver`:

   ```ruby
   # 1.x
   fcm = NOTIFY_FCM.new('AAAA...server-key...')
   # 2.x, same calls afterwards (prints a one-time deprecation notice)
   fcm = NOTIFY_FCM.new('/path/to/service-account.json')
   ```

   `NOTIFY_FCM.new('AAAA...')` raises `NotifyFcm::LegacyApiKeyError`; the message explains the steps.
3. Handle results instead of 1.x strings: `InvalidRegistration` and `NotRegistered` mean the token is unusable; a payload error
   is no longer reported as `InvalidRegistration`, so pruning on those strings is safe. When some tokens were delivered
   and the batch then stopped, the rest are reported as `Unavailable`, so a 1.x retry never repeats delivered ones.
4. Then move to the new API for retries, concurrency and structured results (`invalid_token?`, `retry_tokens`):

   ```ruby
   fcm = NotifyFcm::Client.new(credentials: ENV.fetch('GOOGLE_APPLICATION_CREDENTIALS'))
   ```

5. 1.x `NOTIFY_FCM` included HTTParty, so its class methods are gone in 2.0: `NOTIFY_FCM.base_uri 'http://proxy/fcm'` becomes
   `NOTIFY_FCM.new(credentials, endpoint: 'https://proxy.example')` (https only); `headers` / `default_options` have no
   equivalent (such options passed to `new` are ignored with a warning); `post` / `get` have none, use `NotifyFcm::Client`.

## Ruby support

MRI 2.0 through 4.0 (the CI matrix runs every minor version). The suite uses no gems beyond the standard library;
see [CONTRIBUTING.md](CONTRIBUTING.md#compatibility-points) for the compatibility points.

## Security notes

* TLS verification is always on; only `https` endpoints are accepted; redirects are never followed.
* Secrets (private key, signed assertion, access token) never appear in `inspect`, error messages or error causes.
* A credentials file may only name Google's token endpoints.
* Response bodies are capped at 1 MiB; connections have open, read and write timeouts.

See [SECURITY.md](SECURITY.md). More: [architecture](docs/architecture/overview.md), [changelog](docs/releases/CHANGELOG.md),
[contract](docs/contracts/v2.0.0-contract.md), [audit](docs/research/2026-12-09-audit.md).

## License

MIT, see [LICENSE](LICENSE). Copyright (c) 2017 Vipin Kumar.
