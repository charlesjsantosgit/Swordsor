import Foundation
import AVFoundation

/// Every sound is synthesized at launch — no asset files, nothing to license.
final class Audio: SoundSink {
    let engine = AVAudioEngine()
    var players: [AVAudioPlayerNode] = []
    var next = 0
    var buffers: [Sfx: [AVAudioPCMBuffer]] = [:]
    let format: AVAudioFormat
    let sr: Double = 44100
    var enabled = true
    let speech = AVSpeechSynthesizer()
    var voices: [String: AVSpeechSynthesisVoice] = [:]
    var lastPlayed: [Sfx: Double] = [:]

    init() {
        format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
        for _ in 0..<14 {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: format)
            players.append(p)
        }
        for s in Sfx.allCases { buffers[s] = (0..<3).map { v in render(s, variant: v) } }
        engine.mainMixerNode.outputVolume = 0.8
        do { try engine.start() } catch { NSLog("Swordsor audio failed: \(error)") }
        for p in players { p.play() }
        for v in AVSpeechSynthesisVoice.speechVoices() where v.language.hasPrefix("en") {
            if voices[v.name] == nil || v.language == "en-US" { voices[v.name] = v }
        }
    }

    var running: Bool { engine.isRunning }

    func play(_ s: Sfx, volume: Float, pan: Float) {
        guard enabled, engine.isRunning, let set = buffers[s], !set.isEmpty else { return }
        let now = CACurrentMediaTime()
        if let last = lastPlayed[s], now - last < 0.03 { return }
        lastPlayed[s] = now
        let p = players[next]
        next = (next + 1) % players.count
        p.stop()
        p.volume = volume
        p.pan = pan
        p.scheduleBuffer(set.randomElement()!, at: nil, options: [], completionHandler: nil)
        p.play()
    }

    func say(_ text: String, voice: String, rate: Float) {
        guard enabled else { return }
        let u = AVSpeechUtterance(string: text)
        u.voice = voices[voice] ?? voices["Ralph"] ?? voices["Fred"] ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = rate
        u.volume = 1
        if speech.isSpeaking { speech.stopSpeaking(at: .word) }
        speech.speak(u)
    }

    // MARK: - synthesis

    private func render(_ s: Sfx, variant v: Int) -> AVAudioPCMBuffer {
        let dur: Double
        switch s {
        case .trombone: dur = 2.4
        case .fanfare: dur = 1.3
        case .clang, .parry: dur = 0.9
        case .alarm: dur = 0.9
        case .boing: dur = 0.55
        case .respawn, .portal: dur = 0.45
        default: dur = 0.35
        }
        let n = Int(dur * sr)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buf.frameLength = AVAudioFrameCount(n)
        let out = buf.floatChannelData![0]
        var rng = SystemRandomNumberGenerator()
        func noise() -> Double { Double.random(in: -1...1, using: &rng) }
        let detune = 1 + Double(v - 1) * 0.06
        var phase = 0.0, phase2 = 0.0, lp = 0.0, lp2 = 0.0, hp = 0.0, prev = 0.0
        let twoPi = 2 * Double.pi

        for i in 0..<n {
            let t = Double(i) / sr
            var x = 0.0
            switch s {
            case .clang, .parry:
                let partials: [(Double, Double, Double)] = [(1, 1, 3.2), (2.76, 0.7, 4.5), (5.4, 0.5, 6), (8.93, 0.35, 8), (13.3, 0.2, 11)]
                let f0 = (s == .parry ? 1180.0 : 820.0) * detune
                for (m, a, k) in partials { x += a * sin(twoPi * f0 * m * t) * exp(-k * t) }
                x += noise() * exp(-t * 90) * 0.8
                x *= 0.32
            case .whoosh:
                let env = sin(min(1, t / 0.28) * Double.pi)
                let cutoff = 0.05 + 0.25 * env
                lp += (noise() - lp) * cutoff
                lp2 += (lp - lp2) * cutoff
                x = (lp - lp2) * env * 3.2
            case .slash:
                x = noise() * exp(-t * 28) * 0.55
                hp = 0.7 * (hp + x - prev); prev = x; x = hp
                x += sin(twoPi * (300 - 200 * t) * t) * exp(-t * 18) * 0.5
            case .bread:
                // a dull crusty thud + crunch
                x = sin(twoPi * (160 * detune - 120 * t) * t) * exp(-t * 16) * 0.8
                x += noise() * exp(-t * 35) * 0.45 * (t.truncatingRemainder(dividingBy: 0.012) < 0.004 ? 1 : 0.3)
            case .slap:
                x = noise() * exp(-t * 60)
                hp = 0.85 * (hp + x - prev); prev = x
                x = hp * 0.9 + sin(twoPi * 110 * t) * exp(-t * 25) * 0.6
            case .boing:
                let f = (180 + 220 * (1 - exp(-t * 12))) * detune * (1 + 0.18 * sin(twoPi * 14 * t) * exp(-t * 3))
                phase += twoPi * f / sr
                x = sin(phase) * exp(-t * 4.5) * 0.7
            case .zap:
                let f = (900 - 700 * t / dur) * detune
                phase += twoPi * f / sr
                x = (phase.truncatingRemainder(dividingBy: twoPi) / Double.pi - 1) * exp(-t * 9) * 0.45
                x += noise() * exp(-t * 30) * 0.2
            case .spatula:
                let f = 520 * detune
                x = (sin(twoPi * f * t) + 0.6 * sin(twoPi * f * 2.4 * t)) * exp(-t * 20) * 0.5
                x += noise() * exp(-t * 80) * 0.5
            case .trombone:
                // the sad trombone: wah wah wah waaaaah
                let notes: [(Double, Double, Double)] = [(0, 0.42, 311.1), (0.45, 0.42, 293.7), (0.9, 0.42, 277.2), (1.35, 1.05, 261.6)]
                for (st, len, f) in notes where t >= st && t < st + len {
                    let lt = t - st
                    let vib = lt > 0.35 ? 1 + 0.025 * sin(twoPi * 6 * lt) : 1
                    let env = min(1, lt / 0.04) * min(1, (st + len - t) / 0.08)
                    phase += twoPi * f * vib / sr
                    var saw = 0.0
                    for h in 1...8 { saw += sin(phase * Double(h)) / Double(h) * (h == 1 ? 1 : 0.6) }
                    x = saw * env * 0.32
                }
                lp += (x - lp) * 0.25
                x = lp
            case .respawn:
                let f = [523.3, 659.3, 784.0, 1046.5][min(3, Int(t / 0.09))]
                phase += twoPi * f / sr
                x = (phase.truncatingRemainder(dividingBy: twoPi) < Double.pi ? 0.25 : -0.25) * exp(-t * 3)
            case .alarm:
                let f = t.truncatingRemainder(dividingBy: 0.3) < 0.15 ? 880.0 : 660.0
                phase += twoPi * f / sr
                x = (phase.truncatingRemainder(dividingBy: twoPi) < Double.pi ? 0.22 : -0.22) * min(1, (dur - t) / 0.1)
            case .portal:
                let f = 200 + 1600 * t / dur
                phase += twoPi * f / sr
                phase2 += twoPi * f * 1.5 / sr
                x = (sin(phase) + 0.5 * sin(phase2)) * sin(t / dur * Double.pi) * 0.35
            case .fanfare:
                let seq: [(Double, Double)] = [(0, 523.3), (0.13, 659.3), (0.26, 784.0), (0.45, 1046.5)]
                for (st, f) in seq where t >= st {
                    let lt = t - st
                    x += (sin(twoPi * f * lt) + 0.4 * sin(twoPi * f * 2 * lt) + 0.2 * sin(twoPi * f * 3 * lt)) * exp(-lt * (st == 0.45 ? 2.2 : 6)) * 0.18
                }
            case .block:
                x = sin(twoPi * 240 * t) * exp(-t * 40) * 0.5 + noise() * exp(-t * 120) * 0.3
            case .lunge:
                let env = sin(min(1, t / 0.18) * Double.pi)
                lp += (noise() - lp) * (0.1 + 0.4 * env)
                x = lp * env * 1.4
            case .honk:
                let f = 330 * detune
                phase += twoPi * f / sr
                var sq = 0.0
                for h in stride(from: 1, through: 9, by: 2) { sq += sin(phase * Double(h)) / Double(h) }
                x = sq * min(1, t / 0.02) * min(1, (0.3 - t) / 0.05) * 0.35
                if t > 0.3 { x = 0 }
            }
            out[i] = Float(max(-1, min(1, x)))
        }
        return buf
    }
}
