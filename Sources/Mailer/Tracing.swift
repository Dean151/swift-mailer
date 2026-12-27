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

import Tracing

/// Runs `operation` in a span which records the transport and the outcome,
/// but no address, content, credentials or provider message.
///
/// The error is described with attributes, not recorded as is: tracers would
/// export its whole description.
func withMailSpan(
    _ name: String,
    transport: String,
    _ operation: () async throws(MailerError) -> SentMessage
) async throws(MailerError) -> SentMessage {
    let result: Result<SentMessage, MailerError> = await withSpan(name, ofKind: .client) { span in
        span.attributes["mailer.transport"] = transport
        do throws(MailerError) {
            let sent = try await operation()
            span.attributes["mailer.accepted_by"] = sent.transport
            return .success(sent)
        } catch {
            span.attributes["error.type"] = error.kind.label
            span.attributes["mailer.transient"] = error.isTransient
            if let status = error.status {
                span.attributes["mailer.status"] = status
            }
            if let code = error.providerCode {
                span.attributes["mailer.provider_code"] = code
            }
            span.setStatus(SpanStatus(code: .error))
            return .failure(error)
        }
    }
    return try result.get()
}

extension MailerError.Kind {
    /// The name of the case, without its explanation.
    fileprivate var label: String {
        switch self {
        case .invalidEmail: "invalidEmail"
        case .unsupported: "unsupported"
        case .connectionFailed: "connectionFailed"
        case .timeout: "timeout"
        case .rejected: "rejected"
        case .accountRejected: "accountRejected"
        case .cancelled: "cancelled"
        case .allTransportsFailed: "allTransportsFailed"
        }
    }
}
