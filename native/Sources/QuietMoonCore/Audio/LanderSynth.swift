// Procedural lander sound, a port of src/lander/LanderAudio.ts. The web
// version builds a Web Audio graph; here the same graph is rendered sample by
// sample (biquads with the Web Audio coefficient formulas, setTargetAtTime
// smoothing, exponential ramps, a dynamics compressor on the master), so it
// runs inside any audio callback and can be tested offline.
//
// - Engine: looped noise through a low-pass plus a sub-bass sawtooth rumble;
//   level and brightness follow the effective throttle.
// - RCS: band-passed hiss following the attitude command magnitude.
// - Touchdown: low thud on first leg contact, scaled by impact speed.
// - Crash: crack + long bang + body boom + sub thump + metallic ring + debris.
//
// Threading: `update`, `touchdown`, `crash`, `silence` and `muted` are called
// from the game thread; `render` from the audio thread. Commands go through a
// locked queue that the audio thread drains without ever blocking on it.

import Foundation

public final class LanderSynth: @unchecked Sendable {
    // LanderAudio.ts constants
    static let masterGain = 0.8
    static let engineNoiseGain = 0.55
    static let engineRumbleGain = 0.35
    static let engineCutoffMin = 120.0, engineCutoffMax = 900.0
    static let rumbleHzMin = 38.0, rumbleHzMax = 55.0
    static let engineSmoothing = 0.08
    static let rcsGain = 0.18
    static let rcsSmoothing = 0.04
    static let touchdownFullSpeed = 3.0
    static let touchdownMinGain = 0.25
    static let crashGain = 3.0
    static let crashDuration = 2.6
    static let crashDebrisHits = 7

    public let sampleRate: Double

    private enum Command {
        case update(throttle: Double, rcs: Double)
        case silence
        case touchdown(Double)
        case crash
        case muted(Bool)
    }
    private let lock = NSLock()
    private var pending: [Command] = []

    // ---- audio-thread state ----
    private var time = 0.0                // seconds rendered so far
    private var noise = WhiteNoise(seed: 0x9e37_79b9)
    private var engineFilter = Biquad()
    private var rumbleFilter = Biquad()
    private var rcsFilter = Biquad()
    private var engineGain = Smoothed(0), engineCutoff = Smoothed(LanderSynth.engineCutoffMin)
    private var rumbleGain = Smoothed(0), rumbleHz = Smoothed(LanderSynth.rumbleHzMin)
    private var rcsGainP = Smoothed(0)
    private var master = Smoothed(LanderSynth.masterGain)
    private var rumblePhase = 0.0
    private var voices: [Voice] = []
    private var compressor: Compressor

    public init(sampleRate: Double, muted: Bool = false) {
        self.sampleRate = sampleRate
        compressor = Compressor(sampleRate: sampleRate)
        master = Smoothed(muted ? 0 : Self.masterGain)
        rumbleFilter.set(.lowpass, frequency: 110, q: 1, sampleRate: sampleRate)
        rcsFilter.set(.bandpass, frequency: 2200, q: 0.9, sampleRate: sampleRate)
        engineFilter.set(.lowpass, frequency: Self.engineCutoffMin, q: 0.7, sampleRate: sampleRate)
    }

    // MARK: Game-thread API

    /// Per-frame continuous sources: effective throttle and attitude command magnitude, both 0...1.
    public func update(throttle: Double, rcs: Double) { send(.update(throttle: throttle, rcs: rcs)) }
    /// Cut all continuous sources immediately.
    public func silence() { send(.silence) }
    /// Leg contact thud; impact speed in m/s, positive down.
    public func touchdown(impactSpeed: Double) { send(.touchdown(impactSpeed)) }
    /// Hull impact / tip-over.
    public func crash() { send(.crash) }
    public func setMuted(_ muted: Bool) { send(.muted(muted)) }

    private func send(_ c: Command) {
        lock.lock()
        pending.append(c)
        lock.unlock()
    }

    // MARK: Audio thread

    /// Renders `frames` mono samples.
    public func render(into out: UnsafeMutablePointer<Float>, frames: Int) {
        if lock.try() {
            let commands = pending
            pending.removeAll(keepingCapacity: true)
            lock.unlock()
            for c in commands { apply(c) }
        }
        let dt = 1 / sampleRate
        let kEngine = 1 - exp(-dt / Self.engineSmoothing)
        let kRcs = 1 - exp(-dt / Self.rcsSmoothing)
        let kMaster = 1 - exp(-dt / 0.02)
        for i in 0..<frames {
            engineGain.step(kEngine); engineCutoff.step(kEngine)
            rumbleGain.step(kEngine); rumbleHz.step(kEngine)
            rcsGainP.step(kRcs); master.step(kMaster)
            if i % 32 == 0 {
                engineFilter.set(.lowpass, frequency: engineCutoff.value, q: 0.7, sampleRate: sampleRate)
            }
            var s = 0.0
            // Engine noise (same looped buffer feeds engine and RCS in the web; independent noise sounds the same)
            let n = noise.next()
            if engineGain.value > 1e-5 { s += engineFilter.process(n) * engineGain.value }
            // Rumble sawtooth
            rumblePhase += rumbleHz.value * dt
            if rumblePhase >= 1 { rumblePhase -= 1 }
            let saw = 2 * rumblePhase - 1
            let r = rumbleFilter.process(saw)
            s += r * rumbleGain.value
            if rcsGainP.value > 1e-5 { s += rcsFilter.process(noise.next()) * rcsGainP.value }
            // One-shots
            var v = 0
            while v < voices.count {
                if let sample = voices[v].next(time: time, dt: dt, noise: &noise, sampleRate: sampleRate) {
                    s += sample
                    v += 1
                } else {
                    voices.swapAt(v, voices.count - 1)
                    voices.removeLast()
                }
            }
            s *= master.value
            s = compressor.process(s)
            // Soft limit above 0.8: the compressor has no look-ahead, so the crash's opening
            // transient would otherwise hit the hard clamp. The ceiling is 0.98, not 1: tanh
            // rounds to exactly 1 for large inputs, so a 0.2 range still produced full-scale samples.
            let a = abs(s)
            if a > 0.8 { s = (s < 0 ? -1 : 1) * (0.8 + 0.18 * tanh((a - 0.8) / 0.18)) }
            out[i] = Float(s)
            time += dt
        }
    }

    private func apply(_ c: Command) {
        switch c {
        case let .update(throttle, rcs):
            let t = min(max(throttle, 0), 1)
            let level = pow(t, 0.7)
            engineGain.target = level * Self.engineNoiseGain
            engineCutoff.target = Self.engineCutoffMin + (Self.engineCutoffMax - Self.engineCutoffMin) * t
            rumbleGain.target = level * Self.engineRumbleGain
            rumbleHz.target = Self.rumbleHzMin + (Self.rumbleHzMax - Self.rumbleHzMin) * t
            rcsGainP.target = min(max(rcs, 0), 1) * Self.rcsGain
        case .silence:
            engineGain = Smoothed(0)
            rumbleGain = Smoothed(0)
            rcsGainP = Smoothed(0)
        case let .muted(m):
            master.target = m ? 0 : Self.masterGain
        case let .touchdown(speed):
            let strength = Self.touchdownMinGain + (1 - Self.touchdownMinGain) * min(max(speed / Self.touchdownFullSpeed, 0), 1)
            let now = time
            voices.append(.oscillator(Osc(shape: .sine, start: now, stop: now + 0.5, f0: 90, f1: 35, fRamp: 0.25,
                                          g0: 0.9 * strength, gRamp: 0.45, gainStart: now)))
            noiseBurst(at: now, duration: 0.12, gain: 0.35 * strength, cutoff: 400, .lowpass)
        case .crash:
            apply(.silence)
            let now = time, g = Self.crashGain
            noiseBurst(at: now, duration: 0.08, gain: g, cutoff: 6000, .highpass)
            noiseBurst(at: now, duration: Self.crashDuration, gain: g, cutoff: 4000, .lowpass, sweepTo: 60)
            noiseBurst(at: now + 0.02, duration: 1.2, gain: g * 0.7, cutoff: 250, .lowpass)
            voices.append(.oscillator(Osc(shape: .triangle, start: now, stop: now + 1.9, f0: 90, f1: 18, fRamp: 1.4,
                                          g0: g, gRamp: 1.8, gainStart: now)))
            for hz in [180.0, 470, 1130] {
                voices.append(.oscillator(Osc(shape: .square, start: now, stop: now + 1.0, f0: hz * 1.03, f1: hz, fRamp: 0.6,
                                              g0: 0.25 * g, gRamp: 0.89, gainStart: now + 0.01)))
            }
            for i in 0..<Self.crashDebrisHits {
                let at = now + 0.25 + Double(i) * 0.22 + Double(i % 2) * 0.07
                let level = g * 0.5 * (1 - Double(i) / Double(Self.crashDebrisHits))
                noiseBurst(at: at, duration: 0.09, gain: level, cutoff: 1500 + Double(i % 3) * 600, .bandpass)
            }
        }
    }

    private func noiseBurst(at: Double, duration: Double, gain: Double, cutoff: Double, _ type: Biquad.Kind, sweepTo: Double? = nil) {
        var f = Biquad()
        f.set(type, frequency: cutoff, q: 1, sampleRate: sampleRate)
        voices.append(.noise(NoiseBurst(start: at, duration: duration, gain: gain, cutoff: cutoff, sweepTo: sweepTo,
                                        kind: type, filter: f)))
    }
}

// MARK: - DSP building blocks

struct Smoothed {
    var value: Double
    var target: Double
    init(_ v: Double) { value = v; target = v }
    @inline(__always) mutating func step(_ k: Double) { value += (target - value) * k }
}

struct WhiteNoise {
    var state: UInt32
    init(seed: UInt32) { state = seed }
    @inline(__always) mutating func next() -> Double {
        state ^= state << 13; state ^= state >> 17; state ^= state << 5
        return Double(state) / Double(UInt32.max) * 2 - 1
    }
}

/// Biquad with the Web Audio API coefficient formulas (Q in dB for low/high-pass).
struct Biquad {
    enum Kind { case lowpass, highpass, bandpass }
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    mutating func set(_ kind: Kind, frequency: Double, q: Double, sampleRate: Double) {
        let f = min(max(frequency, 1), sampleRate * 0.49)
        let w0 = 2 * Double.pi * f / sampleRate
        let cw = cos(w0), sw = sin(w0)
        var nb0: Double, nb1: Double, nb2: Double
        let alpha: Double
        switch kind {
        case .lowpass:
            alpha = sw / (2 * pow(10, q / 20))
            nb0 = (1 - cw) / 2; nb1 = 1 - cw; nb2 = (1 - cw) / 2
        case .highpass:
            alpha = sw / (2 * pow(10, q / 20))
            nb0 = (1 + cw) / 2; nb1 = -(1 + cw); nb2 = (1 + cw) / 2
        case .bandpass:
            alpha = sw / (2 * max(q, 1e-4))
            nb0 = alpha; nb1 = 0; nb2 = -alpha
        }
        let a0 = 1 + alpha
        b0 = nb0 / a0; b1 = nb1 / a0; b2 = nb2 / a0
        a1 = -2 * cw / a0; a2 = (1 - alpha) / a0
    }

    @inline(__always) mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}

/// Exponential ramp v0 -> v1 over [t0, t1] (Web Audio exponentialRampToValueAtTime), held after.
@inline(__always) func expRamp(_ v0: Double, _ v1: Double, _ t: Double, _ t0: Double, _ t1: Double) -> Double {
    if t <= t0 { return v0 }
    if t >= t1 { return v1 }
    return v0 * pow(v1 / v0, (t - t0) / (t1 - t0))
}

struct NoiseBurst {
    let start: Double, duration: Double, gain: Double, cutoff: Double
    let sweepTo: Double?
    let kind: Biquad.Kind
    var filter: Biquad
    var counter = 0
}

struct Osc {
    enum Shape { case sine, triangle, square }
    let shape: Shape
    let start: Double, stop: Double
    let f0: Double, f1: Double, fRamp: Double
    let g0: Double, gRamp: Double, gainStart: Double
    var phase = 0.0
}

enum Voice {
    case noise(NoiseBurst)
    case oscillator(Osc)

    /// Next sample, or nil once the voice has finished.
    mutating func next(time: Double, dt: Double, noise: inout WhiteNoise, sampleRate: Double) -> Double? {
        switch self {
        case var .noise(b):
            if time >= b.start + b.duration + 0.05 { return nil }
            if time < b.start { return 0 }
            if let sweep = b.sweepTo, b.counter % 32 == 0 {
                b.filter.set(b.kind, frequency: expRamp(b.cutoff, sweep, time, b.start, b.start + b.duration), q: 1, sampleRate: sampleRate)
            }
            b.counter += 1
            let g = expRamp(b.gain, 0.001, time, b.start, b.start + b.duration)
            let s = b.filter.process(noise.next()) * g
            self = .noise(b)
            return s
        case var .oscillator(o):
            if time >= o.stop { return nil }
            if time < o.start { return 0 }
            let f = expRamp(o.f0, o.f1, time, o.start, o.start + o.fRamp)
            o.phase += f * dt
            o.phase -= floor(o.phase)
            let wave: Double
            switch o.shape {
            case .sine: wave = sin(2 * Double.pi * o.phase)
            case .triangle: wave = 1 - 4 * abs(o.phase - 0.5)
            case .square: wave = o.phase < 0.5 ? 1 : -1
            }
            // Gain holds its default (1) until setValueAtTime, as in Web Audio
            let g = time < o.gainStart ? 1 : expRamp(o.g0, 0.001, time, o.gainStart, o.gainStart + o.gRamp)
            self = .oscillator(o)
            return wave * g
        }
    }
}

/// Web Audio DynamicsCompressorNode approximation: threshold -12 dB, knee 6, ratio 12,
/// attack 2 ms, release 250 ms, with its automatic makeup gain.
struct Compressor {
    let threshold = -12.0, knee = 6.0, ratio = 12.0
    let attackCoeff: Double, releaseCoeff: Double
    var envelopeDb = -120.0
    let makeup: Double

    init(sampleRate: Double) {
        attackCoeff = exp(-1 / (0.002 * sampleRate))
        releaseCoeff = exp(-1 / (0.25 * sampleRate))
        // Web Audio makeup gain: (1 / curve(0 dB))^0.6
        let full = -12.0 + (0 - -12.0) / 12.0
        makeup = pow(1 / pow(10, full / 20), 0.6)
    }

    func curve(_ db: Double) -> Double {
        let over = db - threshold
        if 2 * over < -knee { return db }
        if 2 * abs(over) <= knee { return db + (1 / ratio - 1) * (over + knee / 2) * (over + knee / 2) / (2 * knee) }
        return threshold + over / ratio
    }

    mutating func process(_ x: Double) -> Double {
        let db = 20 * log10(max(abs(x), 1e-6))
        let coeff = db > envelopeDb ? attackCoeff : releaseCoeff
        envelopeDb = coeff * envelopeDb + (1 - coeff) * db
        let gainDb = curve(envelopeDb) - envelopeDb
        return x * pow(10, gainDb / 20) * makeup
    }
}
