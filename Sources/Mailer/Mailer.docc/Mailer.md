# ``Mailer``

Send e-mail through SMTP or a provider's HTTP API, chosen by a DSN, with failover.

## Overview

Messages are the `Email` values of swift-smtp, which this module re-exports. ``Mailer/Mailer`` validates them and hands them to a ``MailTransport``. Every failure is a ``MailerError``, whose ``MailerError/isTransient`` property tells whether to try again later, and ``MailerError/retryAfter`` how long to wait when the provider says so.

SMTP is built in. HTTP providers come from the other products of the package, and are passed explicitly:

```swift
import Mailer
import MailerPostmark

let mailer = try Mailer(
    dsn: "failover(postmark+api://KEY@default smtp://user:pass@smtp.example.com:465)",
    providers: [.postmark]
)
try await mailer.send(email)
```

## Topics

### Sending

- ``Mailer/Mailer``
- ``MailTransport``
- ``SentMessage``
- ``MailerError``

### Choosing a transport

- <doc:DSNFormat>
- ``MailProvider``
- ``MailerDSN``
- ``TransportDSN``
- ``MailerDSNError``

### Transports

- ``SMTPTransport``
- ``FailoverTransport``
- ``RoundRobinTransport``
- ``InMemoryTransport``
- ``NullTransport``
