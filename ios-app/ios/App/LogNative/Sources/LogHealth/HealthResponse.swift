import Foundation

/// Bounds a callback-based HealthKit operation even when it never calls back.
func awaitHealthResponse<Value: Sendable>(
    timeout: Duration = .seconds(25),
    start: (AsyncThrowingStream<Value, Error>.Continuation) -> Void
) async throws -> Value {
    try Task.checkCancellation()
    let (responses, reply) = AsyncThrowingStream<Value, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
    defer { reply.finish() }
    start(reply)

    return try await waitForHealthResponse(responses, timeout: timeout, timeoutError: .timedOut)
}

func waitForHealthResponse<Value: Sendable>(
    _ responses: AsyncThrowingStream<Value, Error>,
    timeout: Duration,
    timeoutError: HealthSyncError
) async throws -> Value {
    return try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask {
            var iterator = responses.makeAsyncIterator()
            guard let value = try await iterator.next() else { throw CancellationError() }
            return value
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw timeoutError
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return value
    }
}
