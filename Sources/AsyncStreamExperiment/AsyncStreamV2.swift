
public struct AsyncStreamV2<Element> {
  internal typealias Storage = _AsyncStreamStorage<
    Element, Never, Continuation.Termination
  >

  public struct Continuation: Sendable {
    public enum Termination: Sendable {
      case finished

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

    public func finish() {
      storage.terminate(.finished(nil))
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
    let produce: () async -> Element?

    init(
      storage: Storage? = nil,
      produce: @escaping () async -> Element?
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
  ) {
    let storage: Storage = .init(
      bufferingPolicy: limit.asStorageBufferingPolicy()
    )
    context = _Context(storage: storage, produce: storage.next)
    build(Continuation(storage: storage))
  }

  public init(
    unfolding produce: nonisolated(nonsending) @escaping @Sendable () async -> sending Element?,
    onCancel: sending (() -> Void)? = nil
  ) {
    let _unfoldingStorage = _UnfoldingStorage(
      produce: produce,
      onCancel: onCancel)

    self.context = _Context {
      return await withTaskCancellationHandler {
        return await _unfoldingStorage.next()
      } onCancel: {
        _unfoldingStorage.terminate()
      }
    }
  }
}

extension AsyncStreamV2: AsyncSequence {
  public struct Iterator: AsyncIteratorProtocol {
    let context: _Context

    public mutating func next() async -> Element? {
      await context.produce()
    }

    public mutating func next(isolation actor: isolated (any Actor)?) async -> Element? {
      await context.produce()
    }
  }

  public func makeAsyncIterator() -> Iterator {
    return Iterator(context: context)
  }
}

extension AsyncStreamV2.Continuation {
  @discardableResult
  public func yield(
    with result: __shared sending Result<Element, Never>
  ) -> YieldResult {
    switch result {
    case .success(let val):
      return storage.yield(val).asStreamYieldResult()
    }
  }

  @discardableResult
  public func yield() -> YieldResult where Element == Void {
    return storage.yield(()).asStreamYieldResult()
  }
}

extension AsyncStreamV2 {
  public static func makeStream(
    of elementType: Element.Type = Element.self,
    bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded
  ) -> (stream: AsyncStreamV2<Element>, continuation: AsyncStreamV2<Element>.Continuation) {
    var continuation: AsyncStreamV2<Element>.Continuation!
    let stream = AsyncStreamV2<Element>(bufferingPolicy: limit) { continuation = $0 }
    return (stream: stream, continuation: continuation!)
  }
}

extension AsyncStreamV2: @unchecked Sendable where Element: Sendable { }

extension AsyncStreamV2.Continuation.YieldResult: Sendable where Element: Sendable { }

extension AsyncStreamV2.Continuation: Hashable {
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
