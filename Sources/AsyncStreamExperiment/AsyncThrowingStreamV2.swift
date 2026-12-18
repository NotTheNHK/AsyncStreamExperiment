
public struct AsyncThrowingStreamV2<Element, Failure: Error> {
  internal typealias Storage = _AsyncStreamStorage<
    Element, Failure, Continuation.Termination
  >

  public struct Continuation: Sendable {
    public enum Termination: Sendable {
      case finished(Failure?)

      case cancelled
    }

    public enum YieldResult {
      case enqueued(remaining: Int)

      case dropped(Element)

      case terminated
    }

    public enum BufferingPolicy: Sendable {
      case unbounded

      case bufferingOldest(Int)

      case bufferingNewest(Int)
    }

    let storage: Storage

    @discardableResult
    public func yield(_ value: sending Element) -> YieldResult {
      storage.yield(value).asStreamYieldResult()
    }

    public func finish(throwing error: __owned Failure? = nil) {
      storage.terminate(.finished(error))
    }

    public var onTermination: (@Sendable (Termination) -> Void)? {
      get {
        return unbox(storage.getOnTermination())
      }
      nonmutating set {
        storage.setOnTermination(box(newValue))
      }
    }
  }

  final class _Context {
    let storage: Storage?
    let produce: () async throws(Failure) -> Element?

    init(
      storage: Storage? = nil,
      produce: @escaping () async throws(Failure) -> Element?
    ) {
      self.storage = storage
      self.produce = produce
    }

    deinit {
      storage?.terminate(.cancelled)
    }
  }

  let context: _Context

  public init(
    _ elementType: Element.Type = Element.self,
    bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded,
    _ build: (Continuation) -> Void
  ) where Failure == Error {
    let storage: Storage = .init(
      bufferingPolicy: limit.asStorageBufferingPolicy()
    )
    context = _Context(storage: storage, produce: storage.next)
    build(Continuation(storage: storage))
  }

  public init(
    _ elementType: Element.Type = Element.self,
    _ failureType: Failure.Type = Failure.self,
    bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded,
    _ build: (Continuation) -> Void
  ) {
    let storage: Storage = .init(
      bufferingPolicy: limit.asStorageBufferingPolicy()
    )
    context = _Context(storage: storage, produce: storage.next)
    build(Continuation(storage: storage))
  }

  public init(
    unfolding produce: nonisolated(nonsending) @escaping @Sendable () async throws(Failure) -> Element?,
    onCancel: sending (() -> Void)? = nil
  ) where Failure == Error {
    let _unfoldingStorage = _UnfoldingStorage(
      produce: produce,
      onCancel: onCancel)

    self.context = _Context { () throws(Failure) in
      return try await withTaskCancellationHandler { () throws(Failure) in
        return try await _unfoldingStorage.next()
      } onCancel: {
        _unfoldingStorage.terminate()
      }
    }
  }

  public init(
    unfolding produce: nonisolated(nonsending) @escaping @Sendable () async throws(Failure) -> Element?,
    onCancel: sending (() -> Void)? = nil
  ) {
    let _unfoldingStorage = _UnfoldingStorage(
      produce: produce,
      onCancel: onCancel)

    self.context = _Context { () throws(Failure) in
      return try await withTaskCancellationHandler { () throws(Failure) in
        return try await _unfoldingStorage.next()
      } onCancel: {
        _unfoldingStorage.terminate()
      }
    }
  }
}

extension AsyncThrowingStreamV2: AsyncSequence {
  public struct Iterator: AsyncIteratorProtocol {
    let context: _Context

    public mutating func next() async throws -> Element? {
      return try await context.produce()
    }

    public mutating func next(isolation actor: isolated (any Actor)?) async throws(Failure) -> Element? {
      return try await context.produce()
    }
  }

  public func makeAsyncIterator() -> Iterator {
    return Iterator(context: context)
  }
}

extension AsyncThrowingStreamV2.Continuation {
  @discardableResult
  public func yield(
    with result: __shared sending Result<Element, Failure>
  ) -> YieldResult where Failure == Error {
    switch result {
    case .success(let val):
      return storage.yield(val).asStreamYieldResult()
    case .failure(let err):
      storage.terminate(.finished(err))
      return .terminated
    }
  }

  @discardableResult
  public func yield(
    with result: __shared sending Result<Element, Failure>
  ) -> YieldResult {
    switch result {
    case .success(let val):
      return storage.yield(val).asStreamYieldResult()
    case .failure(let err):
      storage.terminate(.finished(err))
      return .terminated
    }
  }

  @discardableResult
  public func yield() -> YieldResult where Element == Void {
    storage.yield(()).asStreamYieldResult()
  }
}

extension AsyncThrowingStreamV2 {
  public static func makeStream(
    of elementType: Element.Type = Element.self,
    throwing failureType: Failure.Type = Failure.self,
    bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded
  ) -> (stream: AsyncThrowingStreamV2<Element, Failure>, continuation: AsyncThrowingStreamV2<Element, Failure>.Continuation) where Failure == Error {
    var continuation: AsyncThrowingStreamV2<Element, Failure>.Continuation!
    let stream = AsyncThrowingStreamV2<Element, Failure>(bufferingPolicy: limit) { continuation = $0 }
    return (stream: stream, continuation: continuation!)
  }

  public static func makeStream(
    of elementType: Element.Type = Element.self,
    throwing failureType: Failure.Type = Failure.self,
    bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded
  ) -> (stream: AsyncThrowingStreamV2<Element, Failure>, continuation: AsyncThrowingStreamV2<Element, Failure>.Continuation) {
    var continuation: AsyncThrowingStreamV2<Element, Failure>.Continuation!
    let stream = AsyncThrowingStreamV2<Element, Failure>(bufferingPolicy: limit) { continuation = $0 }
    return (stream: stream, continuation: continuation!)
  }
}

extension AsyncThrowingStreamV2: @unchecked Sendable where Element: Sendable { }

extension AsyncThrowingStreamV2.Continuation.YieldResult: Sendable where Element: Sendable { }

extension AsyncThrowingStreamV2.Continuation: Hashable {
  public func hash(into hasher: inout Hasher) {
    return hasher.combine(ObjectIdentifier(storage))
  }
  public var hashValue: Int {
    return _hashValue(for: self)
  }
  public static func == (lhs: Self, rhs: Self) -> Bool {
    return lhs.storage === rhs.storage
  }
}
