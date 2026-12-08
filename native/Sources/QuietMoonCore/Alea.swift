// Swift port of the `alea` npm package (Johannes Baagøe's Alea PRNG, v0.9).
// It must reproduce the JavaScript sequence bit for bit: every seeded
// structure in the game (terrain noise, craters, missions, pads) is derived
// from it, so a single difference would give a different moon.

/// Formats a number the way JavaScript's `String(number)` does for the
/// values the game uses as seeds (integers). Non-integers fall back to
/// Swift's shortest representation, which matches JS for typical values.
@inlinable
public func jsNumberString(_ value: Double) -> String {
    if value == value.rounded(.towardZero), abs(value) < 1e21 {
        if value == 0 { return "0" }
        return String(Int64(value))
    }
    return String(value)
}

/// Mash hash from Alea; state persists across calls like the JS closure.
struct Mash {
    private var n: Double = 4_022_871_197 // 0xefc8249d

    @inline(__always)
    private static func toUint32(_ x: Double) -> Double {
        // JS `x >>> 0` for finite non-negative x below 2^53.
        Double(UInt32(truncatingIfNeeded: UInt64(x)))
    }

    mutating func callAsFunction(_ data: String) -> Double {
        for unit in data.utf16 {
            n += Double(unit)
            var h = 0.02519603282416938 * n
            n = Mash.toUint32(h)
            h -= n
            h *= n
            n = Mash.toUint32(h)
            h -= n
            n += h * 4_294_967_296.0 // 2^32
        }
        return Mash.toUint32(n) * 2.3283064365386963e-10 // 2^-32
    }
}

/// Alea pseudo-random generator. `next()` returns a Double in [0, 1).
public struct Alea {
    private var s0: Double
    private var s1: Double
    private var s2: Double
    private var c: Double = 1

    /// Seeds from string arguments, exactly as `alea(...args)` with each
    /// argument converted by `toString()`.
    public init(strings args: [String]) {
        var mash = Mash()
        s0 = mash(" ")
        s1 = mash(" ")
        s2 = mash(" ")
        for arg in args {
            s0 -= mash(arg)
            if s0 < 0 { s0 += 1 }
            s1 -= mash(arg)
            if s1 < 0 { s1 += 1 }
            s2 -= mash(arg)
            if s2 < 0 { s2 += 1 }
        }
    }

    /// `alea(seed)` for a numeric seed.
    public init(_ seed: Double) {
        self.init(strings: [jsNumberString(seed)])
    }

    /// `alea(seed)` for an integer seed.
    public init(_ seed: Int) {
        self.init(strings: [String(seed)])
    }

    @inline(__always)
    public mutating func next() -> Double {
        let t = 2_091_639 * s0 + c * 2.3283064365386963e-10
        s0 = s1
        s1 = s2
        c = t.rounded(.towardZero) // t | 0 (t is always in [0, 2^22))
        s2 = t - c
        return s2
    }

    /// `random.uint32()`: next() scaled to [0, 2^32).
    public mutating func uint32() -> Double {
        next() * 4_294_967_296.0
    }
}

/// Reference-type wrapper so a generator can be shared by closures, like the
/// JavaScript function object.
public final class AleaRNG {
    public var state: Alea
    public init(_ alea: Alea) { state = alea }
    public func callAsFunction() -> Double { state.next() }
}
