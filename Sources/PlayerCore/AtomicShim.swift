#if ARTT_MACOS13
import CAtomicShim

// Versão para macOS 13: o `Atomic` do módulo Synchronization só existe a partir do macOS 15.
// Este tipo tem a mesma forma de uso (load/store/exchange/add com ordem de memória), sem trava,
// para o motor de áudio compilar igual nas duas versões. Só entra na compilação com
// ARTT_CUE_MACOS13 (ver Package.swift e build_app.sh); a versão para macOS 15 usa o da Apple.

/// Valor que cabe num atômico de 64 bits.
public protocol AtomicShimValue {
    static func encode(_ value: Self) -> Int64
    static func decode(_ raw: Int64) -> Self
}

extension Bool: AtomicShimValue {
    @inline(__always) public static func encode(_ value: Bool) -> Int64 { value ? 1 : 0 }
    @inline(__always) public static func decode(_ raw: Int64) -> Bool { raw != 0 }
}

extension Int: AtomicShimValue {
    @inline(__always) public static func encode(_ value: Int) -> Int64 { Int64(value) }
    @inline(__always) public static func decode(_ raw: Int64) -> Int { Int(truncatingIfNeeded: raw) }
}

extension Int64: AtomicShimValue {
    @inline(__always) public static func encode(_ value: Int64) -> Int64 { value }
    @inline(__always) public static func decode(_ raw: Int64) -> Int64 { raw }
}

extension UInt32: AtomicShimValue {
    @inline(__always) public static func encode(_ value: UInt32) -> Int64 { Int64(value) }
    @inline(__always) public static func decode(_ raw: Int64) -> UInt32 { UInt32(truncatingIfNeeded: raw) }
}

extension Optional: AtomicShimValue where Wrapped == UnsafeMutableRawPointer {
    @inline(__always) public static func encode(_ value: Self) -> Int64 { Int64(Int(bitPattern: value)) }
    @inline(__always) public static func decode(_ raw: Int64) -> Self { UnsafeMutableRawPointer(bitPattern: Int(truncatingIfNeeded: raw)) }
}

public struct AtomicLoadOrdering: Sendable {
    let raw: Int32
    public static let relaxed = AtomicLoadOrdering(raw: 0)
    public static let acquiring = AtomicLoadOrdering(raw: 2)
    public static let sequentiallyConsistent = AtomicLoadOrdering(raw: 5)
}

public struct AtomicStoreOrdering: Sendable {
    let raw: Int32
    public static let relaxed = AtomicStoreOrdering(raw: 0)
    public static let releasing = AtomicStoreOrdering(raw: 3)
    public static let sequentiallyConsistent = AtomicStoreOrdering(raw: 5)
}

public struct AtomicUpdateOrdering: Sendable {
    let raw: Int32
    public static let relaxed = AtomicUpdateOrdering(raw: 0)
    public static let acquiring = AtomicUpdateOrdering(raw: 2)
    public static let releasing = AtomicUpdateOrdering(raw: 3)
    public static let acquiringAndReleasing = AtomicUpdateOrdering(raw: 4)
    public static let sequentiallyConsistent = AtomicUpdateOrdering(raw: 5)
}

public final class Atomic<Value: AtomicShimValue>: @unchecked Sendable {
    private let storage: UnsafeMutableRawPointer

    public init(_ value: Value) { storage = artt_atomic64_create(Value.encode(value)) }
    deinit { artt_atomic64_destroy(storage) }

    @inline(__always) public func load(ordering: AtomicLoadOrdering) -> Value {
        Value.decode(artt_atomic64_load(storage, ordering.raw))
    }

    @inline(__always) public func store(_ value: Value, ordering: AtomicStoreOrdering) {
        artt_atomic64_store(storage, Value.encode(value), ordering.raw)
    }

    @inline(__always) @discardableResult
    public func exchange(_ value: Value, ordering: AtomicUpdateOrdering) -> Value {
        Value.decode(artt_atomic64_exchange(storage, Value.encode(value), ordering.raw))
    }
}

extension Atomic where Value == Int {
    @inline(__always) @discardableResult
    public func add(_ delta: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let old = Int(truncatingIfNeeded: artt_atomic64_fetch_add(storage, Int64(delta), ordering.raw))
        return (old, old &+ delta)
    }
}
#endif
