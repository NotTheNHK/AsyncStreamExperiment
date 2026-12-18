
internal final class OnTerminationBox<
  Element, Failure: Error, Termination
>: Sendable {
  typealias Storage = _AsyncStreamStorage<Element, Failure, Termination>
  typealias OnTermination = @Sendable (Termination) -> Void
  typealias Map = @Sendable (Storage.Continuation.Termination) -> Termination

  let onTermination: OnTermination
  let map: Map

  init(
    onTermination: @escaping OnTermination,
    map: @escaping Map
  ) {
    self.onTermination = onTermination
    self.map = map
  }

  func callAsFunction(_ terminationReason: Storage.Continuation.Termination) {
    onTermination(map(terminationReason))
  }
}

// MARK: - AsyncStream Shims

// BufferingPolicy

extension AsyncStreamV2.Continuation.BufferingPolicy {
  func asStorageBufferingPolicy()
  -> AsyncStreamV2<Element>.Storage.Continuation.BufferingPolicy {
    switch self {
    case .unbounded:
      return .unbounded

    case let .bufferingOldest(limit):
      return .bufferingOldest(limit)

    case let .bufferingNewest(limit):
      return .bufferingNewest(limit)
    }
  }
}

// TerminationHandler & Termination

extension AsyncStreamV2.Continuation {
  internal typealias Storage = AsyncStreamV2<Element>.Storage

  func asStreamTermination(
    _ terminationReason: Storage.Continuation.Termination
  ) -> Termination {
    switch terminationReason {
    case .finished:
      return .finished

    case .cancelled:
      return .cancelled
    }
  }

  func box(
    _ onTermination: (@Sendable (Termination) -> Void)?
  ) -> OnTerminationBox<Element, Never, Termination>? {
    guard let onTermination else { return nil }

    return .init(onTermination: onTermination, map: asStreamTermination)
  }

  func unbox(
    _ onTerminationBox: OnTerminationBox<Element, Never, Termination>?
  ) -> (@Sendable (Termination) -> Void)? {
    return onTerminationBox?.onTermination
  }
}

// YieldResult

extension _AsyncStreamStorage.Continuation.YieldResult {
  func asStreamYieldResult()
  -> AsyncStreamV2<Element>.Continuation.YieldResult {
    switch self {
    case let .enqueued(remaining):
      return .enqueued(remaining: remaining)

    case let .dropped(element):
      return .dropped(element)

    case .terminated:
      return .terminated
    }
  }
}

// MARK: - AsyncThrowingStream Shims

// BufferingPolicy

extension AsyncThrowingStreamV2.Continuation.BufferingPolicy {
  func asStorageBufferingPolicy()
  -> AsyncThrowingStreamV2<Element, Failure>.Storage.Continuation.BufferingPolicy {
    switch self {
    case .unbounded:
      return .unbounded

    case let .bufferingOldest(limit):
      return .bufferingOldest(limit)

    case let .bufferingNewest(limit):
      return .bufferingNewest(limit)
    }
  }
}

// TerminationHandler & Termination

extension AsyncThrowingStreamV2.Continuation {
  internal typealias Storage = AsyncThrowingStreamV2<Element, Failure>.Storage

  func asStreamTermination(
    _ terminationReason: Storage.Continuation.Termination
  ) -> Termination {
    switch terminationReason {
    case let .finished(failure):
      return .finished(failure)

    case .cancelled:
      return .cancelled
    }
  }

  func box(
    _ onTermination: (@Sendable (Termination) -> Void)?
  ) -> OnTerminationBox<Element, Failure, Termination>? {
    guard let onTermination else { return nil }

    return .init(onTermination: onTermination, map: asStreamTermination)
  }

  func unbox(
    _ onTerminationBox: OnTerminationBox<Element, Failure, Termination>?
  ) -> (@Sendable (Termination) -> Void)? {
    return onTerminationBox?.onTermination
  }
}

// YieldResult

extension _AsyncStreamStorage.Continuation.YieldResult {
  func asStreamYieldResult()
  -> AsyncThrowingStreamV2<Element, Failure>.Continuation.YieldResult {
    switch self {
    case let .enqueued(remaining):
      return .enqueued(remaining: remaining)

    case let .dropped(element):
      return .dropped(element)

    case .terminated:
      return .terminated
    }
  }
}
