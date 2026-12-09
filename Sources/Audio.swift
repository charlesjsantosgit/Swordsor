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
    var humPlayers: [AVAudioPlayerNode] = []
    var humSpeed: [AVAudioUnitVarispeed] = []
    var humLevel: [Float] = [0, 0]

    convenience init() { self.init(start: true) }

    init(start: Bool) {
        format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
        guard start else { loadAll(); return }
        for _ in 0..<14 {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: format)
            players.append(p)
        }
        loadAll()
        let humBuf: AVAudioPCMBuffer = humBuffer
        for _ in 0..<2 {
            let p = AVAudioPlayerNode(), vs = AVAudioUnitVarispeed()
            engine.attach(p); engine.attach(vs)
            engine.connect(p, to: vs, format: format)
            engine.connect(vs, to: engine.mainMixerNode, format: format)
            p.volume = 0
            humPlayers.append(p); humSpeed.append(vs)
            p.scheduleBuffer(humBuf, at: nil, options: .loops, completionHandler: nil)
        }
        engine.mainMixerNode.outputVolume = 0.8
        do { try engine.start() } catch { NSLog("Swordsor audio failed: \(error)") }
        for p in players { p.play() }
        for p in humPlayers { p.play() }
        for v in AVSpeechSynthesisVoice.speechVoices() where v.language.hasPrefix("en") {
            if voices[v.name] == nil || v.language == "en-US" { voices[v.name] = v }
        }
    }

    var running: Bool { engine.isRunning }

    // MARK: - recorded clips (Sounds/<sfx>[-n].wav, made by tools/prep_sounds.py); synth fills any gaps

    static let aliases: [Sfx: Sfx] = [.saberHit: .saberClash]
    var fromFile: Set<Sfx> = []
    var humBuffer: AVAudioPCMBuffer!

    static var soundsDir: URL? {
        if let e = ProcessInfo.processInfo.environment["SWORDSOR_SOUNDS"] { return URL(fileURLWithPath: e) }
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Sounds"), FileManager.default.fileExists(atPath: r.path) { return r }
        return nil
    }

    func loadAll() {
        var files: [String: [URL]] = [:]
        if let dir = Audio.soundsDir, let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for u in list where u.pathExtension == "wav" {
                let base = u.deletingPathExtension().lastPathComponent
                let key = base.split(separator: "-").first.map(String.init) ?? base
                files[key, default: []].append(u)
            }
        }
        for s in Sfx.allCases {
            let src = Audio.aliases[s] ?? s
            let loaded = (files[src.rawValue] ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap(loadClip)
            if !loaded.isEmpty { buffers[s] = loaded; fromFile.insert(s) }
            else { buffers[s] = (0..<3).map { v in render(s, variant: v) } }
        }
        humBuffer = files["saberHum"]?.first.flatMap(loadClip) ?? renderHum()
    }

    func loadClip(_ u: URL) -> AVAudioPCMBuffer? {
        guard let f = try? AVAudioFile(forReading: u), f.processingFormat.sampleRate == sr, f.processingFormat.channelCount == 1,
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil else { NSLog("Swordsor: couldn't load \(u.lastPathComponent)"); return nil }
        return b
    }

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

    func hum(_ slot: Int, level: Float, pitch: Float) {
        guard slot < humPlayers.count else { return }
        let target = enabled ? level : 0
        humLevel[slot] += (target - humLevel[slot]) * 0.2      // glide, no zipper noise
        humPlayers[slot].volume = humLevel[slot] < 0.002 ? 0 : humLevel[slot]
        humSpeed[slot].rate = max(0.5, min(2, pitch))
    }

    /// 1 s seamless loop: every frequency is a whole number of Hz.
    fileprivate func renderHum() -> AVAudioPCMBuffer {
        let n = Int(sr)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buf.frameLength = AVAudioFrameCount(n)
        let out = buf.floatChannelData![0]
        for i in 0..<n {
            let t = Double(i) / sr
            var a = 0.0, b = 0.0
            for k in 1...20 {
                a += sin(2 * Double.pi * 92 * Double(k) * t) / pow(Double(k), 0.9)
                if k <= 8 { b += sin(2 * Double.pi * 95 * Double(k) * t) / Double(k) }
            }
            let x = tanh((a + 0.5 * b) * 0.45) * (0.88 + 0.12 * sin(2 * Double.pi * 6 * t))
            out[i] = Float(x * 0.5)
        }
        return buf
    }

    /// Writes every sound effect to WAV files (for listening / checking).
    static func exportWavs(to dir: String) {
        let a = Audio(start: false)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var bufs = Sfx.allCases.map { ($0.rawValue + (a.fromFile.contains($0) ? "" : "~synth"), a.buffers[$0]![0]) }
        bufs.append(("saberHum", a.humBuffer))
        for (name, b) in bufs {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".wav")
            guard let f = try? AVAudioFile(forWriting: url, settings: a.format.settings) else { continue }
            try? f.write(from: b)
            let d = b.floatChannelData![0]
            var peak: Float = 0, clipped = 0
            for i in 0..<Int(b.frameLength) { peak = max(peak, abs(d[i])); if abs(d[i]) >= 0.999 { clipped += 1 } }
            print(String(format: "%-12@ %.2fs peak %.2f%@", name as NSString, Double(b.frameLength) / a.sr, peak, clipped > 0 ? " CLIPPED x\(clipped)" as NSString : "" as NSString))
        }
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

    fileprivate func render(_ s: Sfx, variant v: Int) -> AVAudioPCMBuffer {
        let dur: Double
        switch s {
        case .trombone, .death: dur = 2.4
        case .fanfare: dur = 1.3
        case .clang, .parry: dur = 0.9
        case .alarm: dur = 0.9
        case .boing: dur = 0.55
        case .comboFull: dur = 1.2
        case .swordClash: dur = 1.1
        case .swordHit, .saberHit, .saberIgnite: dur = 0.75
        case .saberClash: dur = 0.8
        case .swordDraw, .saberSwing, .saberOff: dur = 0.6
        case .meatSlap: dur = 0.45
        case .squeak: dur = 0.34
        case .squeakSmall: dur = 0.16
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
        var svf = SVF(sr: sr)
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
            case .trombone, .death:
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
            // ---------- longsword: real-ish steel ----------
            case .swordSwing:
                let bump = pow(sin(min(1, t / 0.3) * Double.pi), 1.5)
                let fc = (1300 + 2600 * bump) * detune
                let (_, band, _) = svf.run(noise(), fc: fc, q: 9)
                phase += twoPi * fc / sr
                x = (band * 2.2 + sin(phase) * 0.07) * bump
            case .swordHit:
                let f0 = 2900 * detune
                let parts: [(Double, Double, Double)] = [(1, 1, 7), (1.53, 0.7, 9), (2.07, 0.5, 11), (2.71, 0.4, 13), (3.39, 0.3, 16), (4.12, 0.2, 20)]
                for (m, a, k) in parts { x += a * sin(twoPi * f0 * m * t) * exp(-k * t) }
                x *= min(1, t / 0.002) * 0.22
                let (_, b, _) = svf.run(noise(), fc: 5200, q: 1.4)
                x += b * exp(-t * 60) * 0.9
                x += sin(twoPi * (190 - 80 * t) * t) * exp(-t * 30) * 0.3
            case .swordClash:
                let f0 = 640 * detune
                let parts: [(Double, Double, Double)] = [(1, 1, 2.2), (2.32, 0.8, 3), (4.25, 0.6, 4), (6.63, 0.45, 5.5), (9.38, 0.3, 7), (12.5, 0.2, 9)]
                for (m, a, k) in parts {
                    let f = f0 * m
                    x += a * (sin(twoPi * f * t) + 0.8 * sin(twoPi * (f + 1.7 * m) * t)) * exp(-k * t)   // twin partials = shimmer
                }
                x *= 0.13
                let n = noise()
                hp = 0.6 * (hp + n - prev); prev = n
                x += hp * exp(-t * 120) * 0.8
                let (_, b, _) = svf.run(n, fc: 3200, q: 3)
                x += b * exp(-t * 25) * 0.35
            case .swordDraw:
                let tt = min(1, t / 0.42)
                let fc = 1800 + 4200 * tt
                let gate = (Int(t * 330) % 3 == 0) ? 0.55 : 1.0
                let (_, b, _) = svf.run(noise(), fc: fc, q: 4)
                x = b * sin(tt * Double.pi * 0.9) * gate * 1.4 * (t < 0.44 ? 1 : 0)
                if t > 0.4 {
                    let lt = t - 0.4
                    for (m, a, k) in [(1.0, 1.0, 6.0), (1.62, 0.6, 9.0), (2.41, 0.4, 12.0)] { x += a * sin(twoPi * 3300 * detune * m * lt) * exp(-k * lt) * 0.18 }
                }
            // ---------- plasma blade: light saber ----------
            case .saberSwing:
                let bump = pow(sin(min(1, t / 0.5) * Double.pi), 2)
                let f = 92 * (1 + 0.65 * bump) * detune
                phase += twoPi * f / sr
                var h = 0.0
                for k in 1...18 { h += sin(phase * Double(k)) / pow(Double(k), 0.9) }
                x = tanh(h * 0.5) * (0.25 + 0.75 * bump) * 0.55
                let (_, b, _) = svf.run(noise(), fc: 500 + 1400 * bump, q: 2)
                x += b * bump * 0.35
            case .saberHit:
                // a sizzling burn: crackle bursts filtered around 2 kHz over a distorted buzz
                let crackle = Double.random(in: 0...1, using: &rng) < 0.5 * exp(-t * 4) ? 1.0 : 0.25
                let n = noise()
                let (_, b, _) = svf.run(n, fc: 2200, q: 1.5)
                x = b * crackle * exp(-t * 4) * 0.9
                phase += twoPi * (140 + 30 * noise()) / sr
                var h = 0.0
                for k in 1...10 { h += sin(phase * Double(k)) / Double(k) }
                x += tanh(h * 3) * exp(-t * 5) * 0.35
                x += n * exp(-t * 120) * 0.4
            case .saberClash:
                let n = noise()
                x = n * exp(-t * 45) * 0.9
                phase += twoPi * (180 + 90 * noise()) / sr
                var h = 0.0
                for k in 1...12 { h += sin(phase * Double(k)) / Double(k) }
                x += tanh(h * 4) * exp(-t * 4) * 0.35
                let spark = Double.random(in: 0...1, using: &rng) < 0.6 * exp(-t * 4) ? 1.0 : 0.15
                let (_, b, _) = svf.run(n, fc: 3800, q: 2)
                x += b * spark * exp(-t * 3.5) * 0.6
                x = tanh(x * 1.4)
            case .saberIgnite:
                let rise = min(1, t / 0.28)
                let f = (28 + 64 * (1 - pow(1 - rise, 2))) * detune
                phase += twoPi * f / sr
                var h = 0.0
                for k in 1...18 { h += sin(phase * Double(k)) / pow(Double(k), 0.9) }
                x = tanh(h * 0.5) * rise * min(1, (dur - t) / 0.15) * 0.6
                let n = noise()
                x += n * exp(-t * 55) * 0.8
                lp += (n - lp) * 0.3
                x += lp * exp(-t * 9) * 0.3
            case .saberOff:
                let f = (92 - 70 * min(1, t / 0.35)) * detune
                phase += twoPi * f / sr
                var h = 0.0
                for k in 1...18 { h += sin(phase * Double(k)) / pow(Double(k), 0.9) }
                x = tanh(h * 0.5) * max(0, 1 - t / 0.4) * 0.5
            // ---------- pool noodle: squeaky toy ----------
            case .squeak, .squeakSmall:
                let small = s == .squeakSmall
                let f0 = (small ? 1500.0 : [950.0, 1180.0, 1050.0][v]) * (small ? detune : 1)
                // variant 2 is a double "squee-squeak"
                let segs: [(Double, Double)] = small ? [(0, 0.12)] : (v == 2 ? [(0, 0.12), (0.15, 0.17)] : [(0, 0.26)])
                for (st, len) in segs where t >= st && t < st + len {
                    let lt = (t - st) / len
                    let f = f0 * (1 + 0.45 * sin(lt * Double.pi)) * (1 + 0.05 * sin(twoPi * 32 * t))
                    phase += twoPi * f / sr
                    let env = min(1, (t - st) / 0.015) * min(1, (st + len - t) / 0.04)
                    x = (tanh(2.6 * sin(phase)) + 0.3 * sin(2 * phase)) * env * 0.38
                    let (_, b, _) = svf.run(noise(), fc: min(6000, f * 2), q: 3)
                    x += b * env * 0.12
                }
            // ---------- trout: wet meat ----------
            case .meatSlap:
                // body thump + wet smack (low-mid band) + a short squelchy tail
                x = sin(twoPi * (120 - 60 * min(1, t * 6)) * t * detune) * exp(-t * 20) * 0.9
                let n = noise()
                lp2 += (n - lp2) * 0.35
                if t < 0.008 { x += lp2 * 1.2 }
                let (_, b, _) = svf.run(n, fc: 1200 - 700 * min(1, t * 5), q: 2.5)
                x += b * exp(-t * 26) * 1.1
                let wet = Double.random(in: 0...1, using: &rng) < 0.3 ? 1.0 : 0.2
                lp += (n - lp) * 0.08
                if t > 0.04 && t < 0.22 { x += lp * wet * exp(-(t - 0.04) * 14) * 1.2 }
                x = tanh(x * 1.5) * 0.8
            case .fishFlap:
                let bump = sin(min(1, t / 0.28) * Double.pi)
                lp += (noise() - lp) * 0.06
                x = lp * bump * (0.6 + 0.4 * sin(twoPi * 22 * t)) * 2.4
            case .combo1, .combo2, .combo3, .combo4, .combo5, .combo6:
                let k = Double(Sfx.allCases.firstIndex(of: s)! - Sfx.allCases.firstIndex(of: .combo1)!)
                let f = 523.3 * pow(2, k / 12) * 2
                x = (sin(twoPi * f * t) + 0.3 * sin(twoPi * f * 2 * t)) * exp(-t * 12) * 0.4
            case .comboFull:
                for (st, f) in [(0.0, 523.3), (0.1, 659.3), (0.2, 784.0), (0.3, 1046.5)] where t >= st {
                    x += sin(twoPi * f * (t - st)) * exp(-(t - st) * 4) * 0.2
                }
            case .honk:
                let f = 330 * detune
                phase += twoPi * f / sr
                var sq = 0.0
                for h in stride(from: 1, through: 9, by: 2) { sq += sin(phase * Double(h)) / Double(h) }
                x = sq * min(1, t / 0.02) * min(1, (0.3 - t) / 0.05) * 0.35
                if t > 0.3 { x = 0 }
            }
            out[i] = Float(x)
        }
        // tame anything that overshoots (resonant filters can) instead of hard-clipping it
        var peak: Float = 0
        for i in 0..<n { peak = max(peak, abs(out[i])) }
        let g: Float = peak > 0.9 ? 0.9 / peak : 1
        for i in 0..<n { out[i] = max(-1, min(1, out[i] * g)) }
        return buf
    }
}

/// Chamberlin state-variable filter, run 2x oversampled so it stays stable up to ~6 kHz.
struct SVF {
    let sr: Double
    var low = 0.0, band = 0.0
    init(sr: Double) { self.sr = sr }
    mutating func run(_ x: Double, fc: Double, q: Double) -> (Double, Double, Double) {
        let f = 2 * sin(Double.pi * min(fc, 6500) / (2 * sr))
        let damp = 1 / max(0.6, q)
        var high = 0.0
        for _ in 0..<2 {
            low += f * band
            high = x - low - damp * band
            band += f * high
        }
        return (low, band, high)
    }
}
