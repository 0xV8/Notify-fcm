# notify_fcm

[![CI](https://github.com/0xV8/Notify-fcm/actions/workflows/ci.yml/badge.svg)](https://github.com/0xV8/Notify-fcm/actions/workflows/ci.yml) [![Gem Version](https://img.shields.io/gem/v/notify_fcm)](https://rubygems.org/gems/notify_fcm)

Send push notifications to Android, iOS and web clients through the **Firebase Cloud Messaging HTTP v1 API**.

Source code: [GitHub](https://github.com/0xV8/Notify-fcm) | [Issues](https://github.com/0xV8/Notify-fcm/issues) | [Changelog](https://github.com/0xV8/Notify-fcm/blob/master/docs/releases/CHANGELOG.md)

* No runtime dependencies: only the Ruby standard library (`net/http`, `openssl`, `json`).
* Service-account (OAuth 2.0) authentication with a shared, thread-safe token cache.
* Bounded retries with exponential backoff, `Retry-After` support and one automatic access-token refresh.
* Concurrent batches over keep-alive connections, with structured per-token results.
* The deprecated `NOTIFY_FCM` class of notify_fcm 1.x keeps working on top of HTTP v1 (see [Legacy usage](#legacy-usage)).

> **Version 2.0 is a rewrite.** Google shut down the legacy FCM API (`/fcm/send`, server keys) in June 2024, so notify_fcm 1.x
> can no longer deliver anything. If you used a server key, follow the [migration guide](#migrating-from-a-server-key-to-a-service-account) or [Upgrading from 1.x](#upgrading-from-1x).

## How to use

1. **Get a service-account key.** In the [Firebase console](https://console.firebase.google.com/) open **Project settings** >
   **Service accounts** > **Generate new private key** and save the JSON file. It is a secret: keep it out of git (add its
   name to `.gitignore`) and store it like a password. The account needs the *Firebase Cloud Messaging API Admin* role, which
   the default `firebase-adminsdk` account has.
2. **Install the gem.** Add it to your Gemfile, or run `gem install notify_fcm`:

   ```ruby
   gem 'notify_fcm', '~> 2.0'
   ```

3. **Point the client at the key**, either by path or through the `GOOGLE_APPLICATION_CREDENTIALS` environment variable
   (see [Credentials](#credentials)):

   ```ruby
   require 'notify_fcm'

   fcm = NotifyFcm::Client.new(credentials: '/path/to/service-account.json')
   # or: export GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json
   #     fcm = NotifyFcm::Client.new
   ```

4. **Get a device token from your client app.** The Android, iOS or web app asks the Firebase SDK for its registration
   token and sends it to your server; see [Retrieve the current registration token](https://firebase.google.com/docs/cloud-messaging/manage-tokens#retrieve-and-store-registration-tokens).
5. **Send one message and handle the result.** `device_token` is the token from step 4; `Device` stands for your own model
   that stores tokens (it is not part of the gem):

   ```ruby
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

6. **Send to many devices** with `fcm.deliver_all(tokens, message)`, where `tokens` is an Array of device tokens and `message`
   has no target. It returns a `BatchResult`; see the example under [API summary](#api-summary).
7. **Coming from 1.x?** Your existing code keeps working once `GOOGLE_APPLICATION_CREDENTIALS` names the key file from step 1;
   that is the one required step. Read [Upgrading from 1.x](#upgrading-from-1x) first.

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
| `NotifyFcm::Client.new(credentials:, project_id:, token_provider:, token_uri:, validate_only:, concurrency:, open_timeout:, read_timeout:, write_timeout:, max_retries:, retry_base_delay:, max_retry_delay:, ca_file:, ca_path:, proxy:, endpoint:)` | client (thread-safe, share it) |
| `client.deliver(message)` | `NotifyFcm::Result` |
| `client.deliver_all(tokens, message, target = 'token')` | `NotifyFcm::BatchResult` |
| `client.close` | closes the idle connections of `deliver`; the client stays usable |

* `deliver` needs exactly one of `token`, `fid`, `topic` or `condition` in the message.
* `deliver_all(tokens, message)` takes an Array of device tokens and a message without a target. FCM deprecates `token` in
  favour of `fid` (the Firebase Installation ID; during the transition `token` also accepts one), so for installation IDs use
  `deliver_all(fids, message, 'fid')` (or `:fid`); `deliver` takes a `'fid'` in the message.
* `data`, `android.data` and `webpush.data` must be Hashes of Strings; the top-level `data` keys `from`, `message_type` and
  those starting with `google.` or `gcm.notification.` are reserved by FCM and refused locally, as is `android` together
  with `android_v2` (or `androidV2`).
* A dry run is a client created with `validate_only: true`.
* Every FCM response is returned as a `Result`; only `AuthenticationError` and `TransportError` (after the retries) are raised.

`Result`: `success?`, `status`, `name`, `message_id`, `error_code`, `error_status`, `error_message`, `retryable?`,
`retry_after`, `invalid_token?`, `token`, `raw`.

`invalid_token?` is the only safe signal to delete a device token. It is true only for `UNREGISTERED` and for the
"not a valid FCM registration token" error; payload errors, quota errors and authentication errors never set it. Only
`UNREGISTERED` is documented by Google as "remove the token": the `INVALID_ARGUMENT` rule is a heuristic on FCM's message
text, kept narrow so that it cannot match payload errors.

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

Errors: `NotifyFcm::Error` (`#original`: the underlying exception) with `ConfigurationError` (`LegacyApiKeyError`), `InvalidMessageError` (`ReservedDataKeyError`: a top-level `data` key that FCM reserves),
`AuthenticationError`, `TransportError` and `RequestError`. `TransportError#status` is the HTTP status when the response
status line had been read before the failure (otherwise nil) and belongs to whichever endpoint failed: a cut-off 200 from the
token endpoint reaches a `deliver` caller as a `TransportError` with status 200 although nothing was sent to FCM. A lost 200
body from FCM itself is returned as a successful `Result`, never retried.

A `401` whose status is `UNAUTHENTICATED` invalidates the access token that was used, fetches a fresh one and retries once
(not counted in `max_retries`); a second one, or a `403 PERMISSION_DENIED` without an FCM error detail, raises
`AuthenticationError`. Errors carry the underlying exception in `#original`; `Exception#cause` is not used (it does not exist on
Ruby 2.0, and a cause could hold secret text).

### Throughput and `concurrency:`

FCM HTTP v1 sends one message per request. `deliver_all` runs up to `concurrency:` (default 32) worker threads, each with its own
keep-alive connection, and fetches the access token once. Throughput grows about linearly up to 32 connections at internet
latency; Google's own Admin SDKs send up to 500 messages at once over HTTP/2, which the standard library cannot do, so more
threads are the way to go faster. `max_retries` defaults to 4 (the Admin SDK's default) with exponential backoff and jitter.

At scale, follow [Google's guidance](https://firebase.google.com/docs/cloud-messaging/scale-fcm): a project can send about
600,000 quota tokens per minute, so ramp traffic up gradually, avoid sending in the two minutes around :00, :15, :30 and :45,
and give retries more room (`retry_base_delay: 10` for high-volume senders).

`QUOTA_EXCEEDED` responses are never retried automatically: they are returned with `retry_after` set to at least 60 seconds
(FCM asks for a minute), also when the response has no `Retry-After` header. Wait that long, then resend `batch.retry_tokens`.
For many recipients consider a topic or condition message instead.

### Connections, proxy and certificate authorities

* `deliver` reuses keep-alive connections: the client keeps up to `concurrency` idle connections and reuses one within 30
  seconds of its last use. A connection is closed instead when its request failed or timed out or the response said
  `Connection: close`, and after any `TransportError` every idle connection is closed, so a retry always opens a new one.
  A forked child process opens its own connections and never touches its parent's. `client.close` closes the idle ones
  (call it before the process exits or forks if you care); the client stays usable. Reuse one client, or call `close`
  when you are done with it: a client that is created for every send and never closed keeps its idle connection until
  it is garbage collected. (`NOTIFY_FCM` closes its connections after every send.)
  Neither `NotifyFcm::Client` nor `NOTIFY_FCM` can be used inside a `Signal.trap` handler: Ruby forbids the Mutex and
  ConditionVariable they need there. Hand the work to another thread (for example through a Queue) instead. A warm `deliver` costs about 0.66 ms of
  local time instead of 5.4 ms, and over the internet it saves the TCP and TLS round trips.
* `proxy:` is `nil` (Net::HTTP's environment handling: `https_proxy`, `no_proxy`), `false` (never a proxy) or
  `'http://[user:password@]host:port'`. It applies to FCM and to the token endpoint; credentials in it are secrets and never
  appear in messages or `inspect`.
* `ca_file:` and `ca_path:` name a CA bundle file and a directory of CA certificates (in addition to the system's). They are
  read once, when the client is created, into one certificate store that every connection shares; an unreadable file or
  directory raises `ConfigurationError`.

## Legacy usage

```ruby
fcm = NOTIFY_FCM.new('/path/to/service-account.json')   # or NOTIFY_FCM.new('API-KEY') with GOOGLE_APPLICATION_CREDENTIALS set
fcm.title = 'My Title'
fcm.body  = 'My Body'
fcm.color = '#000000'
fcm.sound = 'default'
fcm.priority = 'high'          # 'high'/'normal' (also :high, 10, 5)
fcm.data = { 'order_id' => 1234 }

response = fcm.deliver(['token-1', 'token-2'])          # fcm.send([...]) still works and warns
# => { status: 'success', response: { 'multicast_id' => 4287...(Integer), 'success' => 1, 'failure' => 1, 'canonical_ids' => 0,
#                                     'results' => [{ 'message_id' => '...' }, { 'error' => 'NotRegistered' }] } }
```

The facade runs the 1.x pipeline on top of HTTP v1 and returns the 1.x result shape. Only the HTTP transport was replaced:
`build_body`, `message_body`, `response_builder` and `parse_response` are the 1.x public methods again, and a subclass that
overrides them behaves as before (the facade maps the 1.x request body onto a v1 message: `notification`, `data`,
`priority`, `time_to_live`, `collapse_key`, `content_available`, `mutable_content`, `restricted_package_name`; other keys are
ignored with a notice).

| Outcome | Return value |
|---|---|
| batch completed, or stopped after something was delivered | `{status: 'success', response: {...}}` with a result per token in input order: `{'message_id' => id}` or `{'error' => name}` |
| authentication failed (or `PERMISSION_DENIED`), no credentials | `{status: 'failed', response: 'Authentication Error!'}` |
| `INVALID_ARGUMENT` for the request | `{status: 'failed', response: 'Json Fields are invalid'}` |
| 503 or 429 | `{status: 'failed', response: 'Server is temporarily unavailable.'}` |
| other 5xx | `{status: 'failed', response: 'FCM internal server error!'}` |
| every failure is a sender mismatch or a stale token | `{status: 'failed', response: 'MismatchSenderId: ...'}` (wrong project: do not prune tokens) |
| network failure | the Ruby exception is raised, as in 1.x |

Error names are 1.x's: `NotRegistered`, `InvalidRegistration` (only a token FCM calls unusable), `MismatchSenderId`,
`Unavailable`, `InternalServerError`, `InvalidApnsCredential`, `DeviceMessageRateExceeded`, `InvalidParameters`. A list element that
is not a usable token (nil, not a String, empty, invalid UTF-8) gets `InvalidRegistration` and the others are still sent. A token
without a result because the batch stopped is `Unavailable`, so a 1.x retry never repeats delivered ones.

Options of `NOTIFY_FCM.new(credentials, options)`: `:timeout` (open, read and write), `:open_timeout`, `:read_timeout`,
`:write_timeout`, `:http_proxyaddr`, `:http_proxyport`, `:http_proxyuser`, `:http_proxypass`, `:ssl_ca_file`, `:ssl_ca_path`,
`:project_id`, `:concurrency`, `:max_retries`, `:endpoint`, `:token_uri`, `:ca_file`, `:ca_path`, `:proxy`. Defaults are 1.x's:
60 s timeouts and no retries. Other keys (`:headers`, `:verify`, `:debug_output`, ...) are ignored with a notice.
Class-level configuration, as HTTParty had it, still works: `NOTIFY_FCM.default_options`, `default_timeout`, `open_timeout`,
`read_timeout`, `write_timeout`, `http_proxy`, `ssl_ca_file` and `ssl_ca_path` write into the options that `new` merges
under its own; the other HTTParty class methods (`base_uri`, `headers`, `format`, ...) are accepted and ignored with a notice. Subclasses
follow HTTParty's inheritance rule: a setting a parent gains later reaches the subclass on its next read, unless the subclass
already holds that key.

A `NOTIFY_FCM` object survives YAML and Marshal as it did in 1.x (DelayedJob's `fcm.delay.send_notification(ids)`,
`Rails.cache`): the dump holds the variables of the object (`@api_key`, `@options`, the accessors) and never the client; loading
builds the client when the object is first used (loading itself never raises; if the client cannot be built then, for
example because the credentials file is gone, that send returns `Authentication Error!` with one notice and the next send
tries again). A dump holds the credentials argument as you gave it, so when objects are serialized pass a file path (a
String, a `Pathname`, a `Tempfile` or a `File`; the last three are dumped as their path, even if the file is gone), or rely on
`GOOGLE_APPLICATION_CREDENTIALS`, rather than a Hash or JSON text with the private key. An object built from any other
IO-like input (a `StringIO`, a pipe, `$stdin`) cannot be dumped (`TypeError`). The instance variables and private methods that NOTIFY_FCM adds all start with `notify_fcm_`, so a
subclass can own `client`, `dry_run`, `transport` or `connect` without a clash.

`send(tokens)` with an Array, or with a String that is not a method name (a token), delivers; anything else is `Object#send`.
The deprecation line is printed once, on the first `NOTIFY_FCM.new`, only while Ruby's deprecation warnings are enabled
(`-W:deprecated`, `Warning[:deprecated] = true`, or `$VERBOSE` before Ruby 2.7.2), so production logs do not change.
Operational lines (`[notify_fcm] NOTICE: ...`: credentials taken from the environment, ignored options) always print, once
each, through `Kernel#warn` (silenced by `$VERBOSE = nil`). The facade will be removed in 3.0.

## Migrating from a server key to a service account

1. Firebase console > **Project settings** > **Service accounts** > **Generate new private key**. Store the JSON file as a secret
   (never commit it). The account needs the *Firebase Cloud Messaging API Admin* role (or `cloudmessaging.messages.create`).
2. Drop-in step: keep your code and set `GOOGLE_APPLICATION_CREDENTIALS` to the file. The facade keeps the 1.x accessors
   and `send`/`deliver`, and `NOTIFY_FCM.new('AAAA...server-key...')` no longer raises: the key is not used, the
   service account of the environment is, and one notice names its `client_email`. (Or pass the file to the facade instead of
   the key: `NOTIFY_FCM.new('/path/to/service-account.json')`.) Without a service account every send returns
   `'Authentication Error!'` and nothing goes over the network. `NotifyFcm::Client` still raises `LegacyApiKeyError` for a
   server key (`AAAA...:...` of any length, or `AIza` + 35 characters) and its message names both routes.
3. Handle results instead of 1.x strings: `InvalidRegistration` and `NotRegistered` mean the token is unusable; a payload error
   is reported as `InvalidParameters`, never as `InvalidRegistration`, so pruning on those strings is safe. When some tokens were delivered
   and the batch then stopped, the rest are reported as `Unavailable`, so a 1.x retry never repeats delivered ones.
4. Then move to the new API for retries, concurrency and structured results (`invalid_token?`, `retry_tokens`):

   ```ruby
   fcm = NotifyFcm::Client.new(credentials: ENV.fetch('GOOGLE_APPLICATION_CREDENTIALS'))
   ```

5. 1.x `NOTIFY_FCM` included HTTParty. Its class-level configuration still works (see [Legacy usage](#legacy-usage));
   `NOTIFY_FCM.post` / `get` have no equivalent, use `NotifyFcm::Client`.

## Upgrading from 1.x

Code written for notify_fcm 1.x keeps running on 2.0, on the FCM HTTP v1 API.

**What keeps working:** `NOTIFY_FCM.new(key_or_credentials, options)`, the accessors (`body`, `title`, `icon`, `sound`,
`vibrate`, `color`, `priority`), `send_notification`, `fcm.send(tokens)` and `fcm.send(token)`, `build_body`, `message_body`,
`response_builder` and `parse_response` (subclasses that override them), the 1.x return shape (`multicast_id` is an Integer),
1.x error names, the options `:timeout`, `:open_timeout`, `:read_timeout`, `:http_proxy*` and `:ssl_ca_file`, HTTParty-style
class configuration, 60 s timeouts without retries, a quiet log, and `require 'notify_fcm'` loading `cgi`. A subclass's own
`image`, `data` or `click_action` is sent only by its own `message_body` or `build_body`, as with 1.x: the facade itself
sends only values set through its own accessors.

**The one required step:** Google removed server keys, so create a service-account key (Firebase console > Project settings >
Service accounts > Generate new private key; the account needs the *Firebase Cloud Messaging API Admin* role, which the default
`firebase-adminsdk` account has) and set `GOOGLE_APPLICATION_CREDENTIALS` to the file. Nothing else has to change; the facade
prints one notice naming the account it picked up.

**Remaining differences:**

* `canonical_ids` is always 0 and `multicast_id` is generated by the gem, because the multicast API no longer exists; one request
  is sent per token (up to 32 at a time), so allow egress to `oauth2.googleapis.com` and `fcm.googleapis.com` and keep the clock synced.
* `httparty` is not loaded any more (it would bring back a vulnerable dependency): add `gem 'httparty'` to your Gemfile and
  require it if your own code calls HTTParty.
* Stubs of `https://fcm.googleapis.com/fcm/send` (WebMock, VCR) must be re-recorded against the v1 endpoint.
* `NOTIFY_FCM.get`, `.post` and HTTParty's other request methods are not provided: with a path they went to 1.x's
  `base_uri`, `https://fcm.googleapis.com/fcm`, and code that used them, with a path or another URL, should call HTTParty
  itself.
* HTTParty's class settings that 2.0 does not use (`headers`, `base_uri`, `format` and the rest) are accepted and ignored with one
  notice per name and return nil, also when called to read a value, so `NOTIFY_FCM.headers.merge(...)` raises
  `NoMethodError`; `NOTIFY_FCM.default_options` holds only what your code set (1.x's held the legacy `base_uri`).
* A timeout that is not an Integer or a Float greater than zero, such as a String from `ENV` or 0, is ignored with a notice,
  and `:timeout` or the 60 s default applies (1.x ignored a String; most zero or negative values made every 1.x send fail).
* `verify: false` and `debug_output` are ignored (TLS verification is always on); use `ca_file` for a private CA. The server key is not
  shown in `inspect` any more.
* A `color` that is not `#rrggbb` and a `priority` other than `high`/`normal` are dropped with a notice instead of being sent.
* Behaviour that never worked in 1.x is fixed: `send(:symbol)` is `Object#send` again, an unexpected status is never `{}`, a non-JSON
  body does not raise `JSON::ParserError`, caller options cannot replace `Authorization`, and `vibrate` and `priority` have an effect.

## Ruby support

MRI 2.0 through 4.0 (the CI matrix runs every minor version). The suite uses no gems beyond the standard library;
see [CONTRIBUTING.md](https://github.com/0xV8/Notify-fcm/blob/master/CONTRIBUTING.md#compatibility-points) for the compatibility points.

## Security notes

* TLS verification is always on; only `https` endpoints are accepted; redirects are never followed.
* Secrets (private key, signed assertion, access token) never appear in `inspect`, error messages, error causes or `Result`
  fields such as `raw` and `error_message`, also when a server echoes them.
* A credentials file may only name Google's token endpoints.
* Response bodies are capped at 1 MiB; connections have open, read and write timeouts.

See [SECURITY.md](https://github.com/0xV8/Notify-fcm/blob/master/SECURITY.md) and the [changelog](https://github.com/0xV8/Notify-fcm/blob/master/docs/releases/CHANGELOG.md).

## Contributing and support

* [CONTRIBUTING.md](https://github.com/0xV8/Notify-fcm/blob/master/CONTRIBUTING.md): setup, commands and rules for pull requests.
* [Discussions](https://github.com/0xV8/Notify-fcm/discussions): questions and ideas.
* [Issues](https://github.com/0xV8/Notify-fcm/issues): bug reports and feature requests.
* [SECURITY.md](https://github.com/0xV8/Notify-fcm/blob/master/SECURITY.md): report vulnerabilities privately.
* [Code of conduct](https://github.com/0xV8/Notify-fcm/blob/master/.github/CODE_OF_CONDUCT.md).

## License

MIT, see [LICENSE](https://github.com/0xV8/Notify-fcm/blob/master/LICENSE). Copyright (c) 2017 Vipin Kumar.
