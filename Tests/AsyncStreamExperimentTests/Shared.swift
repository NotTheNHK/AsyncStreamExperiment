
import Testing
import AsyncStreamExperiment

struct SomeError: Error, Hashable {
  var value = 0
}


extension AsyncStreamV2.Continuation.YieldResult: Equatable where Element: Equatable {
  public static func == (lhs: AsyncStreamV2.Continuation.YieldResult, rhs: AsyncStreamV2.Continuation.YieldResult) -> Bool {
    switch (lhs, rhs) {
    case (.enqueued(let lhs), .enqueued(let rhs)): lhs == rhs
    case (.dropped(let lhs), .dropped(let rhs)): lhs == rhs
    case (.terminated, .terminated): true
    default: false
    }
  }

  func isEquivalent(to other: Self) -> Bool {
    switch (self, other) {
    case (.enqueued(let lhs), .enqueued(let rhs)): lhs == rhs
    case (.dropped(let lhs), .dropped(let rhs)): lhs == rhs
    case (.terminated, .terminated): true
    default: false
    }
  }
}

extension AsyncThrowingStreamV2.Continuation.YieldResult: Equatable where Element: Equatable {
  public static func == (lhs: AsyncThrowingStreamV2.Continuation.YieldResult, rhs: AsyncThrowingStreamV2.Continuation.YieldResult) -> Bool {
    switch (lhs, rhs) {
    case (.enqueued(let lhs), .enqueued(let rhs)): lhs == rhs
    case (.dropped(let lhs), .dropped(let rhs)): lhs == rhs
    case (.terminated, .terminated): true
    default: false
    }
  }

  func isEquivalent(to other: Self) -> Bool {
    switch (self, other) {
    case (.enqueued(let lhs), .enqueued(let rhs)): lhs == rhs
    case (.dropped(let lhs), .dropped(let rhs)): lhs == rhs
    case (.terminated, .terminated): true
    default: false
    }
  }
}


struct Check {
  @Test
  func doubleCheck1() async throws {
    let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(10))

    var enqueuedCount = 9
    for element in 1...10 {
      switch continuation.yield(element) {
      case .enqueued(remaining: let remaining):
        #expect(remaining == enqueuedCount)
        enqueuedCount -= 1
      default:
        Issue.record("Wrong Value!")
      }
    }

    continuation.finish()

    var streamCount = 1
    for await element in stream {
      #expect(element == streamCount)
      streamCount += 1
    }
  }

  @Test
  func doubleCheck2() async throws {
    let (stream, continuation) = AsyncStreamV2.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(10))

    var enqueuedCount = 9
    for element in 1...10 {
      switch continuation.yield(element) {
      case .enqueued(remaining: let remaining):
        #expect(remaining == enqueuedCount)
        enqueuedCount -= 1
      default:
        Issue.record("Wrong Value!")
      }
    }

    continuation.finish()

    var streamCount = 1
    for await element in stream {
      #expect(element == streamCount)
      streamCount += 1
    }
  }
}


@Suite(.serialized)
struct CheckPrint {
  @Test func checkPrint1() async throws {
    let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(10))

    for element in 1...10 {
      print(continuation.yield(element))
    }

    print(continuation.yield(11))
    print(continuation.finish())

    for await element in stream {
      print(element)
    }
  }

  @Test func checkPrint2() async throws {
    let (stream, continuation) = AsyncStreamV2.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(10))

    for element in 1...10 {
      print(continuation.yield(element))
    }

    print(continuation.yield(11))
    print(continuation.finish())

    for await element in stream {
      print(element)
    }
  }
}

func resultStream(stream: AsyncStream<Result<Int, SomeError>>) async throws(SomeError) {
  for await result in stream {
    switch result {
    case .success(let value):
      print(value)
    case .failure(let error):
      throw error
    }
  }
}

@Test func throwsWhenStreamEmitsFailureResult() async throws {
  let stream = AsyncStream<Result<Int, SomeError>> { continuation in
    continuation.yield(.success(1))
    continuation.yield(.success(2))
    continuation.yield(.success(3))

    continuation.yield(.failure(SomeError()))
    continuation.finish()
  }

  await #expect(throws: SomeError.self) {
    try await resultStream(stream: stream)
  }

  var iterator = stream.makeAsyncIterator()

  #expect(await iterator.next() == nil)
  #expect(await iterator.next() == nil)
  #expect(await iterator.next() == nil)
}

@Suite("Unfolding")
struct UnfoldingTests {
  @Test func base() async throws {
    nonisolated(unsafe) var count = 0

    let stream = AsyncStreamV2<Int> {
      count += 1
      return count
    }

    var iterator = stream.makeAsyncIterator()

    #expect(await iterator.next() == 1)
    #expect(await iterator.next() == 2)
    #expect(await iterator.next() == 3)
  }

  @Test func baseThrowing() async throws {
    nonisolated(unsafe) var count = 0

    let stream = AsyncThrowingStreamV2<Int, Error> {
      count += 1
      return count
    }

    var iterator = stream.makeAsyncIterator()

    #expect(try await iterator.next() == 1)
    #expect(try await iterator.next() == 2)
    #expect(try await iterator.next() == 3)
  }

  @Test func terminateByNil() async throws {
    nonisolated(unsafe) var count = 0

    let stream = AsyncStreamV2<Int> {
      count += 1

      guard count < 2 else { return nil }

      return count
    }

    var iterator = stream.makeAsyncIterator()

    #expect(await iterator.next() == 1)
    #expect(await iterator.next() == nil)
    #expect(await iterator.next() == nil)
  }

  @Test func terminateByNilThrowing() async throws {
    nonisolated(unsafe) var count = 0

    let stream = AsyncThrowingStreamV2<Int, Error> {
      count += 1

      guard count < 2 else { return nil }

      return count
    }

    var iterator = stream.makeAsyncIterator()

    #expect(try await iterator.next() == 1)
    #expect(try await iterator.next() == nil)
    #expect(try await iterator.next() == nil)
  }

  @Test func terminateByTaskCancellation() async throws {
    await Task {
      await confirmation { confirm in
        let stream = AsyncStreamV2<String> {
          return "Hello, World!"
        } onCancel: {
          confirm()
        }

        var iterator = stream.makeAsyncIterator()

        withUnsafeCurrentTask { $0?.cancel() }

        #expect(await iterator.next() == nil)
        #expect(await iterator.next() == nil)
      }
    }.value
  }

  @Test func terminateByTaskCancellationThrowing() async throws {
    try await Task {
      try await confirmation { confirm in
        let stream = AsyncThrowingStreamV2<String, Error> {
          return "Hello, World!"
        } onCancel: {
          confirm()
        }

        var iterator = stream.makeAsyncIterator()

        withUnsafeCurrentTask { $0?.cancel() }

        try #expect(await iterator.next() == nil)
        try #expect(await iterator.next() == nil)
      }
    }.value
  }

  @Test func terminateThrowing() async throws {
    let stream = AsyncThrowingStreamV2<Int, SomeError> { () async throws(SomeError) -> Int in
      throw SomeError()
    }

    var iterator = stream.makeAsyncIterator()

    await #expect(throws: SomeError.self) {
      try await iterator.next()
    }

    await #expect(throws: Never.self) {
      try await iterator.next()
    }

    await #expect(throws: Never.self) {
      try await iterator.next()
    }
  }
}
