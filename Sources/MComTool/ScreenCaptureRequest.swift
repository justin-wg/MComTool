import Foundation
import MComCore

/// Bounds native capture APIs that may not observe Swift task cancellation.
enum ScreenCaptureRequest {
    static func run<Value>(
        seconds: TimeInterval,
        timeoutMessage: String,
        onStop: @escaping @Sendable () -> Void = {},
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let request = ScreenCaptureAsyncRequest<Value>(onStop: onStop)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                request.start(continuation: continuation, seconds: seconds, timeoutMessage: timeoutMessage, operation: operation)
            }
        } onCancel: {
            request.finish(.failure(CancellationError()))
        }
    }
}

private final class ScreenCaptureAsyncRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let onStop: @Sendable () -> Void
    private var result: Result<Value, Error>?
    private var continuation: CheckedContinuation<Value, Error>?
    private var timeout: DispatchWorkItem?
    private var task: Task<Void, Never>?

    init(onStop: @escaping @Sendable () -> Void) { self.onStop = onStop }

    func start(
        continuation: CheckedContinuation<Value, Error>,
        seconds: TimeInterval,
        timeoutMessage: String,
        operation: @escaping @Sendable () async throws -> Value
    ) {
        let timeout = DispatchWorkItem { [weak self] in self?.finish(.failure(ToolError.invalid(timeoutMessage))) }
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        self.continuation = continuation
        self.timeout = timeout
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: timeout)
        let task = Task.detached(priority: .userInitiated) { [self] in
            do {
                try Task.checkCancellation()
                let value = try await operation()
                try Task.checkCancellation()
                finish(.success(value))
            } catch {
                finish(.failure(error))
            }
        }
        lock.lock()
        if result == nil { self.task = task; lock.unlock() }
        else { lock.unlock(); task.cancel() }
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = continuation, timeout = timeout, task = task
        self.continuation = nil; self.timeout = nil; self.task = nil
        lock.unlock()
        timeout?.cancel()
        task?.cancel()
        if case .failure = result { onStop() }
        continuation?.resume(with: result)
    }
}
