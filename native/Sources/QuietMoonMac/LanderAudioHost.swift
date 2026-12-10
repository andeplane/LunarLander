// Plays LanderSynth through AVAudioEngine. Mute (M) is remembered between
// launches, like the web game's localStorage flag.

import AVFoundation
import QuietMoonCore

final class LanderAudioHost {
    private static let mutedKey = "lander.audio.muted"
    private let engine = AVAudioEngine()
    private(set) var synth: LanderSynth?
    private(set) var muted: Bool
    /// UserDefaults, or memory only in headless runs.
    private let store: PreferenceStore

    init(enabled: Bool, store: PreferenceStore) {
        self.store = store
        muted = store.flag(Self.mutedKey)
        guard enabled else { return }
        let output = engine.outputNode.outputFormat(forBus: 0)
        let rate = output.sampleRate > 0 ? output.sampleRate : 48_000
        let synth = LanderSynth(sampleRate: rate, muted: muted)
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let source = AVAudioSourceNode(format: mono) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            synth.render(into: data, frames: Int(frameCount))
            for other in buffers.dropFirst() {
                other.mData?.copyMemory(from: data, byteCount: Int(frameCount) * MemoryLayout<Float>.size)
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: mono)
        do {
            try engine.start()
            self.synth = synth
        } catch {
            print("audio: could not start (\(error.localizedDescription)), playing silently")
        }
    }

    func toggleMuted() {
        muted.toggle()
        store.setFlag(muted, Self.mutedKey)
        synth?.setMuted(muted)
    }
}
