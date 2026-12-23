
import DequeModule
import Synchronization
import Darwin

func _lockWordCount() -> Int {
  let sz =
  unsafe MemoryLayout<os_unfair_lock>.size / MemoryLayout<UnsafeRawPointer>.size
  return max(sz, 1)
}

func _lockInit(_ ptr: UnsafeRawPointer) {
  unsafe UnsafeMutableRawPointer(mutating: ptr)
    .assumingMemoryBound(to: os_unfair_lock.self)
    .initialize(to: os_unfair_lock())
}

func _lock(_ ptr: UnsafeRawPointer) {
  unsafe os_unfair_lock_lock(UnsafeMutableRawPointer(mutating: ptr)
    .assumingMemoryBound(to: os_unfair_lock.self))
}

func _unlock(_ ptr: UnsafeRawPointer) {
  unsafe os_unfair_lock_unlock(UnsafeMutableRawPointer(mutating: ptr)
    .assumingMemoryBound(to: os_unfair_lock.self))
}

fileprivate func _lockCreate() -> UnsafeRawPointer {
  let ptr = unsafe UnsafeMutableRawPointer.allocate(
    byteCount: _lockWordCount() * MemoryLayout<UnsafeRawPointer>.stride,
    alignment: MemoryLayout<UnsafeRawPointer>.alignment
  )

  unsafe _lockInit(ptr)

  return UnsafeRawPointer(ptr)
}

/// The state machine backing the continuation-based variant of `Async{Throwing}Stream`.
///
/// States:
///
///   - `idle`: The stream buffers new elements depending on its `BufferingPolicy`.
///   **The buffer can be empty.**
///   - `waiting`: The stream enqueues new consumers.
///   **The queue is never empty.**
///   - `draining`:  New consumers drain the buffer. **The stream rejects new elements.**
///   **The buffer starts with at least one element.**
///   - `terminating`: New consumers are enqueued. **The stream rejects new elements.**
///   **The queue can be empty.**
///   - `terminated`: **The stream rejects new elements.**
///   **New consumers are resumed immediately.**
///
/// Transitions:
///
/// ```text
/// Current State   Possible Next State
/// -------------   -------------------
/// idle          ->  idle, waiting, draining, terminating, terminated
/// waiting       ->  idle, waiting, terminating
/// draining      ->  draining, terminating, terminated
/// terminating   ->  terminating, terminated
/// terminated    ->  terminated
/// ```
///
/// Actions:
///
/// - `YieldAction`:
///   - `resume`:  The oldest queued consumer is resumed with the newly yielded value.
///   - `none`:  No action is taken.
///
/// - `NextAction`:
///   - `resume`: The new consumer is resumed with the oldest buffered element or `nil`.
///   - `throw`: The new consumer is resumed by throwing an error of type `Failure`.
///   - `none`:  No action is taken.
///
/// - `TerminateAction`:
///   - `finalize`: The `TerminationHandler` and `finalize()` are invoked.
///   - `none`: No action is taken.
///
/// - `FinalizeAction`:
///   - `resume`: All queued consumers are resumed.
///   - `none`: No action is taken.
///
/// Concurrent Behavior:
///
/// The state machine delivers each yielded element to only a **single consumer;**
/// during concurrent iteration, it enqueues new consumers in a **FIFO queue** and
/// **eventually resumes** them.
///
/// Finishing Behavior:
///
/// A stream **terminated due to cancellation is unfinished**,
/// and can be **finished once during finalization** by calling one of the `finish` methods.
/// If no such call occurs during finalization (e.g., in `onTermination`),
/// the stream is **finished automatically** after `onTermination` returns.
@safe
internal final class _AsyncStreamStorage<
  Element, Failure: Error, OnTermination
>: @unchecked Sendable {
  struct Continuation {
    enum BufferingPolicy {
      case unbounded

      case bufferingOldest(Int)

      case bufferingNewest(Int)
    }

    enum YieldResult {
      case enqueued(remaining: Int)

      case dropped(Element)

      case terminated
    }

    enum Termination {
      case finished(Failure?)

      case cancelled
    }
  }

  struct StateMachine: ~Copyable {
    typealias Buffer = UniqueDeque<Disconnected<Element>>
    typealias Consumer = Swift.Continuation<Result<Element?, Failure>, Never>
    typealias Consumers = UniqueDeque<Consumer>
    typealias TerminationReason = Continuation.Termination
    typealias TerminationHandler = OnTerminationBox<Element, Failure, OnTermination>

    enum State: ~Copyable {
      struct Idle: ~Copyable {
        var buffer: Buffer
        let bufferingPolicy: Continuation.BufferingPolicy
        var terminationHandler: TerminationHandler?
      }

      struct Waiting: ~Copyable {
        var consumers: Consumers
        let bufferingPolicy: Continuation.BufferingPolicy
        var terminationHandler: TerminationHandler?
      }

      struct Draining: ~Copyable {
        var buffer: Buffer
        var terminationReason: TerminationReason
        var terminationHandler: TerminationHandler? // TODO: Remove this in a follow-up PR
      }

      struct Terminating: ~Copyable {
        var consumers: Consumers
        var terminationReason: TerminationReason
        var terminationHandler: TerminationHandler? // TODO: Remove this in a follow-up PR
      }

      struct Terminated: ~Copyable {
        var failure: Failure?
        var terminationHandler: TerminationHandler? // TODO: Remove this in a follow-up PR
      }

      case idle(Idle)

      case waiting(Waiting)

      case draining(Draining)

      case terminating(Terminating)

      case terminated(Terminated)
    }

    enum YieldAction: ~Copyable {
      case resume(
        consumer: Consumer,
        element: Disconnected<Element>,
        yieldResult: Disconnected<Continuation.YieldResult>
      )

      case none(yieldResult: Continuation.YieldResult)
    }

    enum NextAction: ~Copyable {
      case resume(
        consumer: Consumer,
        element: Element?
      )

      case `throw`(
        consumer: Consumer,
        failure: Failure
      )

      case none
    }

    enum TerminateAction: ~Copyable {
      case finalize(terminationHandler: TerminationHandler?)

      case none
    }

    enum FinalizeAction: ~Copyable {
      case resume(
        consumers: Consumers,
        failure: Failure?
      )

      case none
    }

    private var state: State

    init(state: consuming State) {
      self.state = state
    }

    init(bufferingPolicy: Continuation.BufferingPolicy) {
      self.state = .idle(.init(
        buffer: Buffer(),
        bufferingPolicy: bufferingPolicy
      ))
    }
  }

  private let stateMachine: Mutex<StateMachine>

  init(bufferingPolicy: Continuation.BufferingPolicy) {
    self.stateMachine = Mutex(StateMachine(
      bufferingPolicy: bufferingPolicy
    ))
  }

  deinit {
    self.terminate(.cancelled)
  }
}

extension _AsyncStreamStorage.StateMachine {
  enum BufferingNewestDecision {
    case append

    case dropOldestValue

    case dropNewValue

    init(bufferCount: Int, limit: Int) {
      if bufferCount < limit && limit > .zero {
        self = .append

      } else if bufferCount >= limit && limit > .zero {
        self = .dropOldestValue

      } else {
        self = .dropNewValue
      }
    }
  }

  func getOnTermination() -> TerminationHandler? {
    switch self.state {
    case .idle(let idle):
      return idle.terminationHandler

    case .waiting(let waiting):
      return waiting.terminationHandler

    case .draining(let draining):
      return draining.terminationHandler

    case .terminating(let terminating):
      return terminating.terminationHandler

    case .terminated(let terminated):
      return terminated.terminationHandler
    }
  }

  mutating func setOnTermination(_ newValue: consuming TerminationHandler?) -> TerminationHandler? {
    let previous: TerminationHandler?

    switch consume self.state {
    case .idle(var idle):
      previous = idle.terminationHandler
      idle.terminationHandler = newValue
      self = .init(state: .idle(idle))

    case .waiting(var waiting):
      previous = waiting.terminationHandler
      waiting.terminationHandler = newValue
      self = .init(state: .waiting(waiting))

    case .draining(var draining):
      previous = draining.terminationHandler
      draining.terminationHandler = newValue
      self = .init(state: .draining(draining))

    case .terminating(var terminating):
      previous = terminating.terminationHandler
      terminating.terminationHandler = newValue
      self = .init(state: .terminating(terminating))

    case .terminated(var terminated):
      previous = terminated.terminationHandler
      terminated.terminationHandler = newValue
      self = .init(state: .terminated(terminated))
    }

    return previous
  }

  mutating func yield(_ value: consuming sending Element) -> YieldAction {
    switch consume self.state {
    case .idle(var idle):
      switch idle.bufferingPolicy {
      case .unbounded:
        idle.buffer.append(Disconnected(value))
        self = .init(state: .idle(idle))
        return .none(yieldResult: .enqueued(remaining: .max))

      case .bufferingOldest(let limit):
        if idle.buffer.count < limit {
          idle.buffer.append(Disconnected(value))
          let count = idle.buffer.count
          self = .init(state: .idle(idle))
          return .none(yieldResult: .enqueued(remaining: limit - count))

        } else {
          self = .init(state: .idle(idle))
          return .none(yieldResult: .dropped(value))
        }

      case .bufferingNewest(let limit):
        let decision = BufferingNewestDecision(
          bufferCount: idle.buffer.count,
          limit: limit
        )

        switch decision {
        case .append:
          idle.buffer.append(Disconnected(value))
          let count = idle.buffer.count
          self = .init(state: .idle(idle))
          return .none(yieldResult: .enqueued(remaining: limit - count))

        case .dropOldestValue:
          let droppedValue = idle.buffer.removeFirst().consume()
          idle.buffer.append(Disconnected(value))
          self = .init(state: .idle(idle))
          return .none(yieldResult: .dropped(droppedValue))

        case .dropNewValue:
          self = .init(state: .idle(idle))
          return .none(yieldResult: .dropped(value))
        }
      }

    case .waiting(var waiting):
      let bufferingPolicy = waiting.bufferingPolicy
      let consumer = waiting.consumers.removeFirst()

      if waiting.consumers.isEmpty {
        self = .init(state: .idle(.init(
          buffer: .init(),
          bufferingPolicy: waiting.bufferingPolicy,
          terminationHandler: waiting.terminationHandler.take()
        )))

      } else {
        self = .init(state: .waiting(waiting))
      }

      switch bufferingPolicy {
      case .unbounded:
        return unsafe .resume(
          consumer: consumer,
          element: Disconnected(value),
          yieldResult: Disconnected(.enqueued(remaining: .max))
        )

      case .bufferingOldest(let limit), .bufferingNewest(let limit):
        return unsafe .resume(
          consumer: consumer,
          element: Disconnected(value),
          yieldResult: Disconnected(.enqueued(remaining: limit))
        )
      }

    case .draining(let draining):
      self = .init(state: .draining(draining))
      return .none(yieldResult: .terminated)

    case .terminating(let terminating):
      self = .init(state: .terminating(terminating))
      return .none(yieldResult: .terminated)

    case .terminated(let terminated):
      self = .init(state: .terminated(terminated))
      return .none(yieldResult: .terminated)
    }
  }

  mutating func next(_ consumer: consuming Consumer) -> sending NextAction {
    switch consume self.state {
    case .idle(var idle):
      if idle.buffer.isEmpty {
        var consumers = Consumers()
        consumers.append(consumer)
        self = .init(state: .waiting(.init(
          consumers: consumers,
          bufferingPolicy: idle.bufferingPolicy,
          terminationHandler: idle.terminationHandler.take()
        )))
        return .none

      } else {
        let element = idle.buffer.removeFirst()
        self = .init(state: .idle(idle))
        return unsafe .resume(
          consumer: consumer,
          element: element.consume()
        )
      }

    case .waiting(var waiting):
      waiting.consumers.append(consumer)
      self = .init(state: .waiting(waiting))
      return .none

    case .draining(var draining):
      let element = draining.buffer.removeFirst()

      switch draining.terminationReason {
      case .finished(let failure) where draining.buffer.isEmpty:
        self = .init(state: .terminated(.init(
          failure: failure,
          terminationHandler: draining.terminationHandler.take()
        )))

      case .cancelled where draining.buffer.isEmpty:
        self = .init(state: .terminating(.init(
          consumers: Consumers(),
          terminationReason: draining.terminationReason,
          terminationHandler: draining.terminationHandler.take()
        )))

      default:
        self = .init(state: .draining(draining))
      }

      return unsafe .resume(
        consumer: consumer,
        element: element.consume()
      )

    case .terminating(var terminating):
      terminating.consumers.append(consumer)
      self = .init(state: .terminating(terminating))
      return .none

    case .terminated(let terminated):
      self = .init(state: .terminated(.init()))

      switch terminated.failure {
      case .some(let failure):
        return unsafe .throw(
          consumer: consumer,
          failure: failure
        )

      case .none:
        return unsafe .resume(
          consumer: consumer,
          element: nil
        )
      }
    }
  }

  mutating func terminate(_ terminationReason: TerminationReason) -> sending TerminateAction {
    switch consume self.state {
    case .idle(var idle):
      switch terminationReason {
      case .finished(let failure) where idle.buffer.isEmpty:
        self = .init(state: .terminated(.init(
          failure: failure
        )))

      case .cancelled where idle.buffer.isEmpty:
        self = .init(state: .terminating(.init(
          consumers: Consumers(),
          terminationReason: terminationReason
        )))

      default:
        self = .init(state: .draining(.init(
          buffer: idle.buffer,
          terminationReason: terminationReason
        )))
      }

      return .finalize(
        terminationHandler: idle.terminationHandler.take()
      )

    case .waiting(var waiting):
      self = .init(state: .terminating(.init(
        consumers: waiting.consumers,
        terminationReason: terminationReason
      )))
      return .finalize(
        terminationHandler: waiting.terminationHandler.take()
      )

    case .draining(var draining):
      if case .cancelled = draining.terminationReason {
        draining.terminationReason = terminationReason
      }
      self = .init(state: .draining(draining))
      return .none

    case .terminating(var terminating):
      if case .cancelled = terminating.terminationReason {
        terminating.terminationReason = terminationReason
      }
      self = .init(state: .terminating(terminating))
      return .none

    case .terminated(let terminated):
      self = .init(state: .terminated(terminated))
      return .none
    }
  }

  mutating func finalize() -> sending FinalizeAction {
    switch consume self.state {
    case .idle(let idle):
      self = .init(state: .idle(idle))
      return .none

    case .waiting(let waiting):
      self = .init(state: .waiting(waiting))
      return .none

    case .draining(var draining):
      if case .cancelled = draining.terminationReason {
        draining.terminationReason = .finished(nil)
      }
      self = .init(state: .draining(draining))
      return .none

    case .terminating(var terminating):
      let failure: Failure?

      switch terminating.terminationReason {
      case .finished(let withFailure):
        failure = withFailure

      case .cancelled:
        failure = nil
      }

      if terminating.consumers.isEmpty {
        self = .init(state: .terminated(.init(
          failure: failure,
          terminationHandler: terminating.terminationHandler.take()
        )))
        return .none

      } else {
        self = .init(state: .terminated(.init(
          terminationHandler: terminating.terminationHandler.take()
        )))
        return unsafe .resume(
          consumers: terminating.consumers,
          failure: failure
        )
      }

    case .terminated(let terminated):
      self = .init(state: .terminated(terminated))
      return .none
    }
  }
}

extension _AsyncStreamStorage {
  func getOnTermination() -> StateMachine.TerminationHandler? {
    return withLock { state in
      return state.getOnTermination()
    }
  }

  func setOnTermination(_ newValue: StateMachine.TerminationHandler?) {
    // The handler we're replacing must be released after the lock is
    // dropped: an adopter may have composed a chain of handlers, and releasing
    // that chain can run arbitrary `deinit` code
    let previous = withLock { state in
      return state.setOnTermination(newValue)
    }
    withExtendedLifetime(previous) {}
  }

  func yield(_ value: consuming sending Element) -> sending Continuation.YieldResult {
    var value = Disconnected(Optional(value))
    let action = withLock { state in
      return state.yield(value.exchange(newValue: nil)!)
    }

    switch consume action {
    case .resume(let consumer, let disconnectedElement, let disconnectedYieldResult):
      consumer.resume(returning: .success(disconnectedElement.consume()))
      return disconnectedYieldResult.consume()

    case .none(let yieldResult):
      return yieldResult
    }
  }

  func next(_ consumer: consuming StateMachine.Consumer) {
    var consumer = Optional(consumer)
    let action = withLock { state in
      return state.next(consumer.take()!)
    }

    switch consume action {
    case .resume(let consumer, let element):
      consumer.resume(returning: .success(element))

    case .throw(let consumer, let failure):
      consumer.resume(returning: .failure(failure))

    case .none:
      return
    }
  }

  nonisolated(nonsending) func next() async throws(Failure) -> sending Element? {
    return try await withTaskCancellationHandler {
      return await withContinuation { consumer in
        self.next(consumer)
      }
    } onCancel: {
      self.terminate(.cancelled)
    }.get()
  }

  func terminate(_ terminationReason: Continuation.Termination) {
    let terminateAction = withLock { state in
      return state.terminate(terminationReason)
    }

    guard
      case .finalize(let terminationHandler) = consume terminateAction
    else { return }

    terminationHandler?(terminationReason)

    let finalizeAction = withLock { state in
      return state.finalize()
    }

    switch consume finalizeAction {
    case .resume(var consumers, let failure):
      if let failure {
        let consumer = consumers.removeFirst()
        consumer.resume(returning: .failure(failure))
      }

      while let consumer = consumers.popFirst() {
        consumer.resume(returning: .success(nil))
      }

    case .none:
      return
    }
  }
}

extension _AsyncStreamStorage {
  private func withLock<Value: ~Copyable>(
    _ body: (inout StateMachine) -> sending Value
  ) -> sending Value {
    return self.stateMachine.withLock(body)
  }
}

@safe
final class _UnfoldingStorage<Element, Failure: Error>: @unchecked Sendable {
  typealias Produce = nonisolated(nonsending) @Sendable () async throws(Failure) -> Element?
  typealias OnCancel = (() -> Void)?

  enum State {
    case producing(
      produce: Produce,
      onCancel: OnCancel
    )

    case terminated
  }

  private let lock: UnsafeRawPointer
  private var state: State

  init(
    produce: @escaping Produce,
    onCancel: sending OnCancel
  ) {
    unsafe self.lock = unsafe _lockCreate()

    self.state = .producing(
      produce: produce,
      onCancel: onCancel
    )
  }

  deinit {
    unsafe self.lock.deallocate()
  }
}

extension _UnfoldingStorage {
  nonisolated(nonsending) func next() async throws(Failure) -> Element? {
    let state = withLock { state in
      return state
    }

    guard
      case .producing(let produce, _) = state
        else { return nil }

    do {
      switch try await produce() {
      case .some(let element):
        return element

      case .none:
        withLock { state in
          state = .terminated
        }
        return nil
      }
    } catch {
      withLock { state in
        state = .terminated
      }
      throw error
    }
  }

  func terminate() {
    let onCancel = withLock { state in
      switch state {
      case .producing(_, let onCancel):
        state = .terminated
        return onCancel

      case .terminated:
        return nil
      }
    }

    onCancel?()
  }
}

extension _UnfoldingStorage {
  @safe
  private func withLock<Value>(
    _ body: (inout State) -> Value
  ) -> Value {
    unsafe _lock(self.lock)

    defer { unsafe _unlock(self.lock) }

    return body(&self.state)
  }
}
