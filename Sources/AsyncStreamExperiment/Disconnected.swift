
struct Disconnected<Value: ~Copyable>: ~Copyable, Sendable {
  private nonisolated(unsafe) var _value: Value

  init(_ value: consuming sending Value) {
    unsafe self._value = value
  }

  consuming func consume() -> sending Value {
    let value = unsafe consume _value
    return value
  }

  @discardableResult
  mutating func exchange(
    newValue: consuming sending Value
  ) -> sending Value {
    let old = unsafe consume _value
    self = Disconnected(newValue)
    return old
  }

  mutating func withValue<Return: ~Copyable, Failure>(
    body: (inout sending Value) throws(Failure) -> Return
  ) throws(Failure) -> Return {
    var value = unsafe consume _value
    let result: Return
    do throws(Failure) {
      result = try body(&value)
    } catch {
      self = Disconnected(value)
      throw error
    }
    self = Disconnected(value)
    return result
  }
}
