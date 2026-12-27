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

import InMemoryTracing
import Testing
import Tracing
@testable import Mailer

@Suite("Tracing")
struct TracingTests {
    /// The tracer can only be set once per process. Each test looks at the
    /// spans of its own trace, since others run at the same time.
    private static let tracer: InMemoryTracer = {
        let tracer = InMemoryTracer()
        InstrumentationSystem.bootstrap(tracer)
        return tracer
    }()

    private func spans(during operation: () async -> Void) async -> [FinishedInMemorySpan] {
        let tracer = Self.tracer
        let traceID = await tracer.withSpan("test") { span in
            await operation()
            return span.traceID
        }
        return tracer.finishedSpans.filter { $0.traceID == traceID && $0.operationName != "test" }
    }

    private func attributes(_ span: FinishedInMemorySpan) -> [String: String] {
        var attributes: [String: String] = [:]
        span.attributes.forEach { key, value in
            attributes[key] = switch value {
            case let .string(value): value
            case let .bool(value): "\(value)"
            case let .int64(value): "\(value)"
            case let .int32(value): "\(value)"
            default: "\(value)"
            }
        }
        return attributes
    }

    @Test("A send is a span with its transport")
    func success() async throws {
        let spans = await spans {
            _ = try? await Mailer(transport: InMemoryTransport(name: "a")).send(.fixture())
        }
        #expect(spans.map(\.operationName) == ["mail send"])
        let span = try #require(spans.first)
        #expect(attributes(span) == ["mailer.transport": "a", "mailer.accepted_by": "a"])
        #expect(span.kind == .client)
        #expect(span.status == nil)
    }

    @Test("Each attempt of a failover is a child span")
    func failover() async throws {
        let down = InMemoryTransport(name: "down", error: MailerError(
            .rejected, isTransient: true, status: 429, providerCode: "slow", providerMessage: "Secret message"
        ))
        let transport = FailoverTransport([down, InMemoryTransport(name: "up")])
        let spans = await spans {
            _ = try? await Mailer(transport: transport).send(.fixture())
        }
        #expect(spans.map(\.operationName) == ["mail attempt", "mail attempt", "mail send"])
        let send = try #require(spans.last)
        #expect(spans.dropLast().allSatisfy { $0.parentSpanID == send.spanID })
        #expect(spans.map(attributes) == [
            [
                "mailer.transport": "down", "error.type": "rejected", "mailer.transient": "true",
                "mailer.status": "429", "mailer.provider_code": "slow",
            ],
            ["mailer.transport": "up", "mailer.accepted_by": "up"],
            ["mailer.transport": "failover(down up)", "mailer.accepted_by": "up"],
        ])
        #expect(spans.map { $0.status?.code } == [.error, nil, nil])
        #expect(spans.allSatisfy { $0.errors.isEmpty && $0.events.isEmpty })
    }

    @Test("An invalid message is a failed span, without explanation")
    func invalidEmail() async throws {
        let spans = await spans {
            _ = try? await Mailer(transport: InMemoryTransport(name: "a")).send(.fixture(to: []))
        }
        let span = try #require(spans.first)
        #expect(attributes(span) == [
            "mailer.transport": "a", "error.type": "invalidEmail", "mailer.transient": "false",
        ])
        #expect(span.status?.code == .error)
        #expect(span.status?.message == nil)
    }
}
