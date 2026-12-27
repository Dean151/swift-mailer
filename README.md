# swift-mailer

[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDean151%2Fswift-mailer%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/Dean151/swift-mailer)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDean151%2Fswift-mailer%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/Dean151/swift-mailer)

One API to send e-mail from Swift servers, through SMTP or a provider's HTTP
API. A DSN chooses the transport, with failover if you want it.

- **Same messages everywhere**: transports take the `Email` type of
  [swift-smtp](https://github.com/Dean151/swift-smtp), so switching providers
  does not touch message code.
- **Configured by a DSN**: changing provider, or adding a fallback, is a change
  of configuration.
- **One error type**: every failure is a `MailerError` that says whether it is
  transient or permanent, ready for retry queues.
- **Privacy**: errors and logs never contain credentials or message content,
  and addresses are redacted from provider messages.

## Products

| Product | Provider | Schemes |
| --- | --- | --- |
| `Mailer` | `.smtp`, `.null` (built in) | `smtp`, `smtps`, `null` |
| `MailerSES` | `.ses` | `ses`, `ses+https`, `ses+api`, `ses+smtp`, `ses+smtps` |
| `MailerPostmark` | `.postmark` | `postmark+api`, `postmark`, `postmark+smtp`, `postmark+smtps` |
| `MailerResend` | `.resend` | `resend+api`, `resend`, `resend+smtp` |
| `MailerMailgun` | `.mailgun` | `mailgun`, `mailgun+https`, `mailgun+api`, `mailgun+smtp`, `mailgun+smtps` |
| `MailerBrevo` | `.brevo` | `brevo+api`, `brevo`, `brevo+smtp` |
| `MailerMailjet` | `.mailjet` | `mailjet+api`, `mailjet`, `mailjet+smtp`, `mailjet+smtps` |
| `MailerSendGrid` | `.sendgrid` | `sendgrid+api`, `sendgrid`, `sendgrid+smtp`, `sendgrid+smtps` |
| `MailerScaleway` | `.scaleway` | `scaleway`, `scaleway+api`, `scaleway+smtp`, `scaleway+smtps` |

## Requirements

- Swift **6.1** or later (Swift 6 language mode)
- Linux, macOS 13+, iOS 16+, tvOS 16+, visionOS 1+

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/Dean151/swift-mailer.git", from: "0.2.0"),
],
targets: [
    .target(
        name: "MyServer",
        dependencies: [
            .product(name: "Mailer", package: "swift-mailer"),
            .product(name: "MailerPostmark", package: "swift-mailer"),
        ]
    ),
]
```

## Usage

```swift
import Mailer
import MailerPostmark

// "failover(postmark+api://KEY@default smtp://user:pass@smtp.example.com:465)"
let mailer = try Mailer(dsn: dsn, providers: [.postmark])

do {
    try await mailer.send(email)
} catch let error where error.isTransient {
    // Network, timeout, rate limit, server error: try again later.
} catch {
    // Invalid message, refused account…: retrying will not help.
}
```

Swift cannot discover the packages you installed, so the providers a DSN may
use are listed in `providers`. Pass `.postmark(httpClient: client)` to use your
own `HTTPClient` instead of the shared one.

Create one `Mailer` and keep it: groups remember which transports are failing.

### Tests

```swift
let outbox = InMemoryTransport()
try await Mailer(transport: outbox).send(email)
#expect(outbox.sent.first?.subject == "Facture")

outbox.error = MailerError(.timeout)   // simulate a failure
```

## DSN format

```
scheme://user:password@host:port?option=value
failover(DSN DSN …)?retry_period=60
roundrobin(DSN DSN …)?retry_period=60
```

| DSN | Options |
| --- | --- |
| `smtp://USER:PASSWORD@HOST:PORT` | `auto_tls`, `require_tls`, `verify_peer`, `local_domain` |
| `ses://ID:SECRET@default` | `region` (`eu-west-1` by default), `session_token` |
| `postmark+api://TOKEN@default` | `message_stream` |
| `resend+api://KEY@default` | |
| `mailgun://KEY:DOMAIN@default` | `region` (`us` by default, or `eu`) |
| `brevo+api://KEY@default` | |
| `mailjet+api://KEY:SECRET@default` | `sandbox` |
| `sendgrid+api://KEY@default` | `region` (`global` by default, or `eu`) |
| `scaleway://PROJECT_ID:SECRET@default` | `region` (`fr-par` by default) |
| `null://null` | Discards messages |

- `default` stands for the provider's usual host.
- Percent-encode special characters: the password `p@ss/word` is written
  `p%40ss%2Fword`.
- `postmark://`, `resend://`, `brevo://`, `mailjet://` and `sendgrid://` use
  SMTP: add `+api` for the HTTP API.
- SMTP never falls back to plain text silently. For a mail catcher in a
  container, use `smtp://mailpit:1025?auto_tls=false`.

The [DSN format reference](Sources/Mailer/Mailer.docc/DSNFormat.md) details
every scheme, option and encryption rule.

## Failover

- Any failure moves on to the next transport, except an invalid message or a
  cancelled task.
- A transport with a network, rate limit, server or account failure is set
  aside for `retry_period`, or for the delay the provider asks for with
  `Retry-After`, then takes its place back. Meanwhile, it is only used if all
  the others fail.
- If every transport fails, the error is transient as soon as one of the
  failures is: that transport may recover. See `MailerError.failures`.
- After a timeout, nobody knows if the message was accepted. Failing over may
  then deliver it twice.

## Retries, logs and traces

- `MailerError.isTransient` tells whether to try again, and `retryAfter` how
  long to wait when the provider says so. The mailer never waits by itself.
- Pass a `logger` to log outcomes. Nothing is logged by default.
- Each message is a `mail send` span of
  [swift-distributed-tracing](https://github.com/apple/swift-distributed-tracing),
  with a `mail attempt` child for each transport a failover tries. Without a
  tracer in your application, this does nothing.
- Logs and spans never contain addresses, content or credentials.

## Limits of the APIs

A message a transport cannot send faithfully fails with `.unsupported`, so a
failover can use another transport.

| | SES, Mailgun | Postmark | Resend | SendGrid | Mailjet | Brevo | Scaleway |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Format | Raw MIME | JSON | JSON | JSON | JSON | JSON | JSON |
| Inline images | Yes | Yes | Yes | Yes | Yes | No | No |
| Several `Reply-To` | Yes | Yes | Yes | Yes | No | No | Yes |
| Only `Bcc` recipients | Yes | No | No | No | No | No | No |
| Same header twice | Yes | Yes | No | No | No | No | Yes |
| `messageID` | Mailgun only | As a header | As a header | As a header | Ignored | Ignored | Ignored |
| `date` | Mailgun only | Ignored | Ignored | Ignored | Ignored | Ignored | Ignored |
| `envelopeSender` | SES only, for bounces | Ignored | Ignored | Ignored | Ignored | Ignored | Ignored |

SendGrid also refuses the same recipient twice among `to`, `cc` and `bcc`.

## Trying it against a real provider

The `MailerDemo` target sends a test message with accents, an emoji and an
attachment. Put `MAILER_DSN`, `MAIL_FROM` and `MAIL_TO` in a git-ignored
`.env` file (see `Demo/MailerDemo/main.swift`), then:

```sh
set -a; source .env; set +a; swift run MailerDemo
```

## Contributions

Issues and PRs welcome.

## License

[MIT](LICENSE) © Thomas Durand.
