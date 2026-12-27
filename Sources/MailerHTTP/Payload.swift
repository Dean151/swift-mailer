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
import Mailer

package enum JSONPayload {
    package static func encode(_ value: some Encodable) -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return Array(try encoder.encode(value))
        } catch {
            // Payloads only hold strings, data and collections of them.
            preconditionFailure("Payload encoding failed: \(error)")
        }
    }
}

extension String {
    /// Replaces line breaks and other control characters with spaces.
    /// `Email.rendered()` encodes them, but JSON APIs receive raw values
    /// and might copy them into headers.
    package var singleLine: String {
        String(String.UnicodeScalarView(unicodeScalars.map {
            $0.properties.generalCategory == .control ? " " : $0
        }))
    }
}

extension Mailbox {
    /// The name, for APIs that take it apart from the address.
    package var nonEmptyName: String? {
        name.flatMap { $0.isEmpty ? nil : $0.singleLine }
    }

    /// `address` or `Name <address>`, the name being quoted if necessary.
    package var formatted: String {
        guard let name = name?.singleLine, !name.isEmpty else {
            return address
        }
        let needsQuotes = name.unicodeScalars.contains { "()<>[]:;@\\,.\"".unicodeScalars.contains($0) }
        guard needsQuotes else {
            return "\(name) <\(address)>"
        }
        let escaped = name.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return "\"\(escaped)\" <\(address)>"
    }
}

extension Email {
    package var textBody: String? {
        switch body {
        case let .text(text), let .alternative(text, _): text
        case .html: nil
        }
    }

    package var htmlBody: String? {
        switch body {
        case let .html(html), let .alternative(_, html): html
        case .text: nil
        }
    }

    /// Additional headers as a dictionary, for APIs that take an object.
    package func headerDictionary(transport: String) throws(MailerError) -> [String: String]? {
        var names: Set<String> = []
        var dictionary: [String: String] = [:]
        for header in additionalHeaders {
            guard names.insert(header.name.lowercased()).inserted else {
                throw MailerError(.unsupported("The API does not accept the same header twice."), transport: transport)
            }
            dictionary[header.name] = header.value.singleLine
        }
        return dictionary.isEmpty ? nil : dictionary
    }

    /// Validates the message for an API that requires a `To` recipient.
    package func validateForJSON(transport: String) throws(MailerError) {
        try validate()
        guard !to.isEmpty else {
            throw MailerError(.unsupported("The API needs at least one \"To\" recipient."), transport: transport)
        }
    }
}

extension Email.Attachment {
    package var contentID: String? {
        switch disposition {
        case .attachment: nil
        case let .inline(contentID): contentID
        }
    }
}
