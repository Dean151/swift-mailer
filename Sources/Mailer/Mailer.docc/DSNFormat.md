# DSN format

Describe a transport, or a group of transports, in a single string.

## Overview

A DSN keeps the choice of transport out of the code: changing provider is a change of configuration. ``MailerDSN`` parses it, and `Mailer(dsn:providers:logger:)` builds the matching transports.

## A single transport

```
scheme://user:password@host:port?option=value&option=value
```

| Part | Meaning |
| --- | --- |
| `scheme` | Required. The provider and, after a `+`, the way to reach it: `postmark+api`, `postmark+smtp`. Case-insensitive. |
| `user`, `password` | The credentials. Their meaning depends on the scheme: an API key is usually the user. |
| `host` | Required. `default` stands for the provider's usual host. IPv6 addresses go in brackets: `[::1]`. |
| `port` | Optional, from 1 to 65535. |
| options | Optional. Options a scheme does not know are ignored, unless stated otherwise below. |

### Special characters

Percent-encode these characters when they are part of a value:

| Where | Characters |
| --- | --- |
| Credentials | `/` `?` `#` `@` `:` `%` `(` `)` and spaces |
| Options | `&` `#` `+` `%` `(` `)` and spaces |

For example, the password `p@ss/word` is written `p%40ss%2Fword`. In options, `+` means a space, so a plus sign is written `%2B`. AWS secret keys and session tokens often contain `/` and `+`.

### Flags

Options described as flags are true with `1`, `true`, `on` or `yes`, and false with any other value. An empty flag keeps its default.

## Groups

```
failover(DSN DSN …)?retry_period=60
roundrobin(DSN DSN …)?retry_period=60
```

- `failover` uses the first transport, and the next ones when it fails. See ``FailoverTransport``.
- `roundrobin` uses each transport in turn, and the next ones when it fails. See ``RoundRobinTransport``.

DSNs are separated by whitespace. `retry_period` is the only option, and is optional: it is the number of seconds during which a failing transport is set aside, 60 by default. When a provider asks for another delay with `Retry-After`, that delay is used instead.

Groups can be nested:

```
failover(roundrobin(ses://ID:SECRET@default postmark+api://TOKEN@default) smtp://user:pass@smtp.example.com)
```

## SMTP

```
smtp://user:password@smtp.example.com:587
```

Always available. The credentials are optional. The encryption depends on the DSN, the first matching rule wins:

| DSN | Encryption | Default port |
| --- | --- | --- |
| `smtps://` | TLS | 465 |
| `auto_tls=false` | None | 25 |
| Port 465 | TLS | |
| No port, remote host | TLS | 465 |
| `localhost`, `127.0.0.1` or `[::1]`, without `require_tls` | None | 25 |
| Anything else | `STARTTLS`, required | 587 |

A server that should offer `STARTTLS` and does not is an error: the connection never falls back to plain text silently. For a mail catcher in a container, use `smtp://mailpit:1025?auto_tls=false`.

| Option | Meaning |
| --- | --- |
| `auto_tls` | Flag, true by default. When false, `smtp://` does not encrypt the connection. |
| `require_tls` | Flag, false by default. When true, `localhost` must be encrypted too. |
| `verify_peer` | Flag, true by default. When false, the server's certificate is not verified. |
| `local_domain` | The name announced to the server with `EHLO`. |

`peer_fingerprint`, `source_ip` and `max_per_second` are not supported, and are refused rather than ignored.

## Providers

Each provider comes from its own product, and must be passed to the mailer. With `+api` and `+https` schemes, a host other than `default` replaces the provider's, always over HTTPS.

### Amazon SES

| DSN | Transport |
| --- | --- |
| `ses://ID:SECRET@default`, `ses+https://`, `ses+api://` | HTTP API |
| `ses+smtp://USER:PASSWORD@default`, `ses+smtps://` | SMTP |

- `region`: the AWS region, `eu-west-1` by default.
- `session_token`: the token of temporary credentials, for the HTTP API.

The SMTP credentials of SES are not the access keys of the API. Without credentials in the DSN, the HTTP API uses the `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN` environment variables. IAM roles are not supported.

### Postmark

| DSN | Transport |
| --- | --- |
| `postmark+api://TOKEN@default` | HTTP API |
| `postmark://TOKEN@default`, `postmark+smtp://`, `postmark+smtps://` | SMTP |

- `message_stream`: the message stream to use, instead of the default transactional one.

### Resend

| DSN | Transport |
| --- | --- |
| `resend+api://KEY@default` | HTTP API |
| `resend://resend:KEY@default`, `resend+smtp://` | SMTP |

### Mailgun

| DSN | Transport |
| --- | --- |
| `mailgun://KEY:DOMAIN@default`, `mailgun+https://`, `mailgun+api://` | HTTP API |
| `mailgun+smtp://USER:PASSWORD@default`, `mailgun+smtps://` | SMTP |

- `region`: `us` by default, or `eu`.

### Brevo

| DSN | Transport |
| --- | --- |
| `brevo+api://KEY@default` | HTTP API |
| `brevo://USER:PASSWORD@default`, `brevo+smtp://` | SMTP |

### Mailjet

| DSN | Transport |
| --- | --- |
| `mailjet+api://KEY:SECRET@default` | HTTP API |
| `mailjet://KEY:SECRET@default`, `mailjet+smtp://`, `mailjet+smtps://` | SMTP |

- `sandbox`: flag, false by default. When true, Mailjet checks messages without delivering them. HTTP API only, refused with SMTP.

### SendGrid

| DSN | Transport |
| --- | --- |
| `sendgrid+api://KEY@default` | HTTP API |
| `sendgrid://KEY@default`, `sendgrid+smtp://`, `sendgrid+smtps://` | SMTP |

- `region`: `global` by default, or `eu` for European subusers.

### Scaleway

| DSN | Transport |
| --- | --- |
| `scaleway://PROJECT_ID:SECRET@default`, `scaleway+api://` | HTTP API |
| `scaleway+smtp://PROJECT_ID:SECRET@default`, `scaleway+smtps://` | SMTP |

- `region`: `fr-par` by default, for the HTTP API.

## Discarding messages

`null://null` accepts every message and sends nothing.
