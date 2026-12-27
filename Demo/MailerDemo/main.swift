//
//  MIT License
//
//  Copyright (c) 2026 Thomas Durand
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import Foundation
import Logging
import Mailer
import MailerBrevo
import MailerMailgun
import MailerMailjet
import MailerPostmark
import MailerResend
import MailerScaleway
import MailerSendGrid
import MailerSES

// Sends one test message through a real transport, configured from the
// environment. Keep the keys in a local, git-ignored `.env` file, with
// single quotes around the DSN:
//
//     MAILER_DSN='failover(postmark+api://KEY@default smtp://USER:PASS@smtp.example.com:465)'
//     MAIL_FROM=contact@example.com
//     MAIL_TO=me@example.org
//     MAIL_BCC=other@example.org   # optional
//
// then run `set -a; source .env; set +a; swift run MailerDemo`.

let environment = ProcessInfo.processInfo.environment

func require(_ name: String) -> String {
    guard let value = environment[name], !value.isEmpty else {
        print("Missing environment variable \(name)")
        exit(1)
    }
    return value
}

var logger = Logger(label: "mailer-demo", factory: { StreamLogHandler.standardOutput(label: $0) })
logger.logLevel = .debug

let email = Email(
    from: Mailbox(require("MAIL_FROM"), name: "swift-mailer ☕️"),
    to: [Mailbox(require("MAIL_TO"), name: "Zoé, destinataire")],
    bcc: environment["MAIL_BCC"].flatMap { $0.isEmpty ? nil : [Mailbox($0)] } ?? [],
    subject: "Test d'envoi : accents, émoji ☕️ et pièce jointe",
    body: .alternative(
        text: """
        Bonjour,

        Ceci est un message de test envoyé par swift-mailer.
        À bientôt ☕️
        """,
        html: """
        <p>Bonjour,</p>
        <p>Ceci est un message de test envoyé par <b>swift-mailer</b>.</p>
        <p>À bientôt ☕️</p>
        """
    ),
    attachments: [
        Email.Attachment(filename: "données.txt", contentType: "text/plain", data: Array("Bonjour ☕️\n".utf8)),
    ]
)

do {
    let mailer = try Mailer(
        dsn: require("MAILER_DSN"),
        providers: [.ses, .postmark, .resend, .mailgun, .brevo, .mailjet, .sendgrid, .scaleway],
        logger: logger
    )
    print("Sending through \(mailer.transport.name)")
    let sent = try await mailer.send(email)
    print("Accepted by \(sent.transport), id: \(sent.id ?? "none")")
} catch let error as MailerError {
    print("Failed: \(error) (transient: \(error.isTransient))")
    exit(1)
} catch {
    print("Failed: \(error)")
    exit(1)
}
