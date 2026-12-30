import AudioStreaming
import Foundation

@main @MainActor struct Check {
  static let hz = 44100
  static func clip(_ seconds: Int, _ sample: (Int) -> (Double, Double)) -> DJBuffer {
    let clip = DJBuffer()!
    var data = [Int16]()
    for n in 0..<(hz * seconds) {
      let (l, r) = sample(n)
      data.append(Int16(l * 32767))
      data.append(Int16(r * 32767))
    }
    precondition(data.withUnsafeBufferPointer { clip.append($0) })
    return clip
  }
  static func checkTempo() throws {
    // Equal peak envelope, with a band-limited change every 800 ms (75/150).
    // These are generated laboratory tones and pulses, no recordings.
    let clip = clip(24) { n in
      let t = Double(n) / 44100
      let carrier = 0.65 * sin(2 * Double.pi * t * 2300)
      let burst = t.truncatingRemainder(dividingBy: 0.8) < 0.08
      let x = carrier + (burst ? 0.09 : 0) * sin(2 * Double.pi * t * 70)
      return (x, x)
    }
    let samples = clip.beatWindow(tail: false)
    let flat = [Float](repeating: 0.72, count: 4800)
    precondition(DJGrid.measure(flat, tail: false, model: nil) == nil)
    let estimate = DJGrid.measure(flat, tail: false, model: nil, samples: samples)
    print("PCM tempo without transients", estimate as Any)
    precondition(abs((estimate?.bpm ?? 0) - 75) < 0.25 && estimate?.reliable == false)
    precondition(
      DJGrid.measure(
        flat, tail: false, model: nil, samples: [Float](repeating: 0, count: samples.count)) == nil)
    var beat = [Float](repeating: 0, count: 1600)
    var down = beat
    for index in 0..<60 {
      let i = 10 + index * 20
      if index % 13 != 1 { beat[i] = 0.8 }
      if index % 4 == 0 { down[i] = 0.7 }
    }
    let m = DJGrid.observations(
      bpm: 150, confidence: 0.81, beat: beat, down: down, offset: 0, duration: 24)
    let grid = DJGrid.measure(flat, tail: false, model: m)
    precondition(grid?.reliable == true && abs((grid?.bpm ?? 0) - 150) < 0.01)
    let noAccent = DJGrid.observations(
      bpm: 150, confidence: 0.81, beat: beat, down: [], offset: 0, duration: 24)
    let unconfirmed = DJGrid.measure(flat, tail: false, model: noAccent)
    precondition(unconfirmed?.hasDownbeat == false && unconfirmed?.reliable == false)
    let padded = DJGrid.observations(
      bpm: 150, confidence: 0.81, beat: beat, down: down, offset: 0, duration: 1)
    precondition(DJGrid.measure(flat, tail: false, model: padded) == nil)
    let low = DJGrid.observations(
      bpm: 150, confidence: 0.01, beat: beat, down: down, offset: 0, duration: 24)
    precondition(DJGrid.measure(flat, tail: false, model: low) == nil)
    let half = DJGrid(bpm: 75, anchor: 0.2)!
    precondition(DJMatch(reference: half, rate: 1, incoming: grid!)?.multiple == 2)
    precondition(DJMatch(reference: half, rate: 1, incoming: unconfirmed!) == nil)
    var old = DJRecord(id: 7, fingerprint: "pcm", head: nil, tail: nil)
    old.analysisVersion = nil
    old.manual = half
    old.pads[7] = 4
    old.cue = 1.2
    let v1 = try JSONDecoder().decode(DJRecord.self, from: JSONEncoder().encode(old))
    precondition(!v1.reusable)
    var replacement = DJRecord(id: 7, fingerprint: "pcm", head: grid, tail: nil)
    replacement.retainEdits(from: v1)
    precondition(
      replacement.reusable && replacement.start == half && replacement.cue == 1.2
        && replacement.pads[7] == 4)
    var changed = DJRecord(id: 7, fingerprint: "different", head: nil, tail: nil)
    changed.retainEdits(from: v1)
    precondition(!changed.reusable && changed.manual == nil && changed.pads.isEmpty)
    print(
      "PASS: compressed 75 BPM, observed 150 BPM peaks, missing accents, padded frames, cache migration"
    )
  }
  static func pulses(_ bpm: Double, _ offset: Double, _ downbeat: Bool = true) -> DJBuffer {
    clip(22) { n in
      let rel = (Double(n) / 44100 - offset) * bpm / 60
      let amp = downbeat && Int(rel) % 4 == 0 ? 0.94 : 0.45
      return rel >= 0 && rel - Double(Int(rel)) < 0.018 ? (amp, amp) : (0, 0)
    }
  }
  static func tone(_ hz: Double, _ level: Double = 0.64) -> DJBuffer {
    clip(4) { n in
      let x = level * sin(2 * Double.pi * hz * Double(n) / 44100)
      return (x, x)
    }
  }
  @discardableResult static func render(_ m: DJMixer, _ n: Int) -> [Float] {
    var l = [Float](repeating: 0, count: n)
    var r = l
    m.render(&l, &r, frames: Int32(n))
    precondition(l.allSatisfy { $0.isFinite && abs($0) < 0.971 })
    precondition(r.allSatisfy { $0.isFinite && abs($0) < 0.971 })
    return l
  }
  static func checkStrip(_ hz: Double, _ change: (inout DJStrip) -> Void) {
    let m = DJMixer()!
    precondition(m.mount(0, tone(hz, 0.3)))
    m.set(.play(true))
    func energy() -> Double {
      let wave = render(m, 16000).suffix(12000)
      return wave.reduce(0.0) { $0 + Double($1) * Double($1) }
    }
    let dry = energy()
    var state = DJStrip()
    change(&state)
    m.set(.mix(state))
    let cut = energy()
    m.set(.mix(DJStrip()))
    let restored = energy()
    precondition(dry > 100 && cut < dry * 0.28 && abs(restored / dry - 1) < 0.03)
  }
  // The same RIFF/PCM bytes exported for the Files → Local Music import check.
  static func checkFixtures(_ folder: String) throws {
    let filenames = ["01-Pulse-120.wav", "02-Pulse-125.wav", "03-Pulse-118.wav", "04-NoGrid.wav"]
    let tempos = [120.0, 125.0, 118.0, 0.0]
    let offsets = [0.215, 0.45, 0.13, 0.0]
    var buffers = [DJBuffer]()
    var heads = [DJGrid?]()
    var tails = [DJGrid?]()
    for (index, name) in filenames.enumerated() {
      let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
      let data = try Data(contentsOf: url)
      precondition(data.starts(with: "RIFF".utf8) && data.count > 44)
      var pcm = Data()
      guard
        let buffer = try DJWaveFile.read(
          url, check: {},
          consume: { part, current, total in
            pcm.append(part)
            precondition(current == pcm.count / 4 && total == (data.count - 44) / 4)
          })
      else { fatalError("WAV fell through") }
      precondition(pcm == data.dropFirst(44))
      buffers.append(buffer)
      let first = buffer.beatWindow(tail: false)
      let last = buffer.beatWindow(tail: true)
      precondition(first.count == min(32 * 22050, buffer.frames / 2) && first.count == last.count)
      if index == 0 {
        let attack = first.firstIndex { abs($0) > 0.01 }!
        precondition(abs(Double(attack) / 22050 - offsets[0]) < 0.002)
        let tailOffset = last.firstIndex { abs($0) > 0.01 }!
        precondition(abs(attack - tailOffset) < 2)
        try verifyWaveContainer(data, folder: folder)
      }
      let envelope = buffer.waveform()
      let head = DJGrid.measure(envelope, tail: false, model: nil, samples: first)
      let tail = DJGrid.measure(envelope, tail: true, model: nil, samples: last)
      heads.append(head)
      tails.append(tail)
      if index == 3 {
        precondition(head == nil && tail == nil)
      } else {
        for grid in [head, tail] {
          guard let grid, grid.reliable else { fatalError("Missing pulse grid") }
          precondition(abs(grid.bpm - tempos[index]) < 0.1)
          precondition(abs((grid.anchor - offsets[index]).remainder(dividingBy: grid.bar)) < 0.01)
        }
      }
    }
    var rate = 1.0
    let engine = DJMixer()!
    precondition(engine.mount(0, buffers[0]) && engine.set(.play(true)))
    for i in 0..<3 {
      let plan = DJTransition(
        out: tails[i], rate: rate, time: 9, duration: 36, incoming: heads[i + 1],
        nextDuration: i == 2 ? 8 : 36)
      precondition(plan.matched == (i < 2))
      let side = i % 2
      precondition(engine.mount(1 - side, buffers[i + 1]))
      precondition(engine.set(.schedule(plan), on: side))
      let elapsed = engine.snapshot[side].time
      let seconds = (plan.start - elapsed) / rate + plan.overlap + 0.1
      let signal = render(engine, Int(seconds * 44100))
      let state = engine.snapshot
      precondition(state.handoffs == i + 1 && state[1 - side].playing && !state[side].playing)
      precondition(signal.map(abs).max()! > 0.05)
      rate = plan.rate
    }
    let low = tone(1000).beatWindow(tail: false).dropFirst(32).dropLast(32)
    let high = tone(16000).beatWindow(tail: false).dropFirst(32).dropLast(32)
    precondition(low.map(abs).max()! > 0.6 && high.map(abs).max()! < 0.015)
    print(
      "PASS: real WAV reader, sample bytes, BeatNet input band/offsets, four files and three handoffs"
    )
    print(
      "PASS: import fixtures, three independent head/tail grids, two matched plans, final unmetered fallback"
    )
  }
  static func verifyWaveContainer(_ data: Data, folder: String) throws {
    let temp = URL(fileURLWithPath: folder).appendingPathComponent("check-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    var padded = data
    padded.insert(contentsOf: Array("JUNK".utf8) + [1, 0, 0, 0, 99, 0], at: 12)
    let size = UInt32(padded.count - 8).littleEndian
    withUnsafeBytes(of: size) { padded.replaceSubrange(4..<8, with: $0) }
    try padded.write(to: temp)
    let decoded = try DJWaveFile.read(temp, check: {}, consume: { _, _, _ in })
    precondition(decoded?.duration == 36)
    var read = 0
    do {
      _ = try DJWaveFile.read(
        temp, check: { if read > 0 { throw CancellationError() } },
        consume: { _, n, _ in read = n })
      fatalError("Cancellation ignored")
    } catch is CancellationError {}
    precondition(read > 0 && read < 44100 * 36)
    try data.dropLast().write(to: temp)
    do {
      _ = try DJWaveFile.read(temp, check: {}, consume: { _, _, _ in })
      fatalError("Accepted truncated wave")
    } catch DJWaveFile.ReadError.malformed {}
    var other = data
    other[22] = 1
    try other.write(to: temp)
    let fallback = try DJWaveFile.read(temp, check: {}, consume: { _, _, _ in })
    precondition(fallback == nil)
  }

  // A boundary strictly beyond the stretcher's pre-read samples must not
  // trigger an audible new attack or break phase history during a live edit.
  static func checkLoopEditsAndBass() {
    let tones = [55.0, 82.0, 247.0, 523.0]
    let level = 5500.0 / 32768
    let reference = clip(4) { n in
      let phase = 2 * Double.pi * Double(n) / Double(hz)
      let x = level * tones.reduce(0.0) { $0 + sin(phase * $1) }
      return (x, x)
    }
    for rate in [0.92, 1.08] {
      let base = DJMixer()!
      let edit = DJMixer()!
      for mixer in [base, edit] {
        precondition(mixer.mount(0, reference.sharedCopy()!))
        precondition(mixer.set(.speed(rate)) && mixer.set(.play(true)))
        render(mixer, hz)
      }
      var samples: [Float] = []
      for i in 0..<8 {
        let end = i % 2 == 0 ? 3.8 : 0.0
        precondition(edit.set(.loop(0, end)))
        let x = render(edit, hz / 4)
        precondition(x == render(base, hz / 4))
        samples += x
      }
      // Measure each tone in 250 ms Hann windows. A single 880 Hz pitch
      // check cannot detect loss of adjacent low-frequency components.
      let block = hz / 4
      var levels: [Double] = []
      for tone in tones {
        var amplitude = 0.0
        for chunk in 0..<8 {
          var re = 0.0
          var im = 0.0
          for i in 0..<block {
            let phase = 2 * Double.pi * Double(i) / Double(hz)
            let x = Double(samples[chunk * block + i]) * (1 - cos(phase * 4))
            re += x * cos(phase * tone)
            im += x * sin(phase * tone)
          }
          amplitude += hypot(re, im) * 2 / Double(block * 8)
        }
        let db = 20 * log10(amplitude / (0.82 * level))
        precondition((-3.0...2.0).contains(db))
        levels.append(db)
      }
      print(
        "PASS: future loop edits sample-identical, \(rate)x 55/82/247/523 Hz change (dB)",
        levels.map { String(format: "%.2f", $0) })
    }
  }

  static func checkStretchedLoop() {
    for rate in [0.92, 1.08] {
      let m = DJMixer()!
      precondition(m.mount(0, tone(880)))
      let start = 0.273
      let length = 0.500003
      m.set(.seek(start))
      m.set(.loop(start, start + length))
      m.set(.speed(rate))
      m.set(.play(true))
      let wave = render(m, 7 * hz)
      let state = m.snapshot.a
      precondition(
        abs(state.loopStart - start) < 1e-6 && abs(state.loopEnd - start - length) < 1e-6)
      let expected = start + (7 * rate).truncatingRemainder(dividingBy: length)
      precondition(abs(state.time - expected) < 1.0 / Double(hz))
      for sec in 1...6 {
        let crossings = (sec * hz..<(sec + 1) * hz).filter { wave[$0 - 1] < 0 && wave[$0] >= 0 }
        precondition(abs(crossings.count - 880) <= 3)
      }
      // A gap on the boundary would be visible in a five millisecond window.
      for lap in 1...12 {
        let i = Int((Double(lap) * length / rate) * Double(hz))
        precondition(wave[(i - 110)..<(i + 110)].map(abs).max()! > 0.17)
      }
    }
    print("PASS: fractional loop endpoints, 12+ wraps at ±8%, pitch, level and cursor")
  }

  static func main() throws {
    checkLoopEditsAndBass()
    checkStretchedLoop()
    if CommandLine.arguments.count > 1 { try checkFixtures(CommandLine.arguments[1]) }
    checkStrip(55) { $0.low = -36 }
    checkStrip(900) { $0.mid = -36 }
    checkStrip(13500) { $0.high = -36 }
    checkStrip(55) { $0.filter = 1 }
    checkStrip(13500) { $0.filter = -1 }
    checkStrip(900) { $0.gain = -12 }
    print("PASS: three-band cuts, high/low pass filters, gain and neutral restoration")
    try! checkTempo()
    let a = pulses(120, 0.215)
    let b = pulses(125, 0.45)
    let c = pulses(118, 0.13)
    let g = DJGrid.measure(a.waveform(), tail: true, model: nil)!
    let h = DJGrid.measure(b.waveform(), tail: false, model: nil)!
    let k = DJGrid.measure(c.waveform(), tail: false, model: nil)!
    print("Grids", g, h, k)
    precondition(abs(g.bpm - 120) < 0.1 && abs(g.anchor - 0.215) < 0.006 && g.reliable)
    precondition(abs(h.bpm - 125) < 0.2 && h.reliable && k.reliable)
    let beats = (0..<42).map { 0.215 + Double($0) * 0.5 }
    let model = DJGrid.Model(
      bpm: 120, confidence: 0.72, beats: beats,
      downbeats: stride(from: 0, to: 42, by: 4).map { beats[$0] })
    let neutral = pulses(120, 0.215, false).waveform()
    precondition(DJGrid.measure(neutral, tail: false, model: nil)?.reliable == false)
    precondition(DJGrid.measure(neutral, tail: false, model: model)?.evidence == .beatNet)
    let weak = DJGrid.Model(bpm: 120, confidence: 0.02, beats: beats, downbeats: beats)
    precondition(DJGrid.measure(neutral, tail: false, model: weak)?.reliable == false)
    precondition(
      DJGrid.measure([Float](repeating: 0, count: 6000), tail: true, model: model) == nil)
    precondition(DJGrid(bpm: .nan, anchor: 0) == nil)
    precondition(DJMatch(reference: g, rate: 1, incoming: DJGrid(bpm: 60, anchor: 0)!)?.rate == 1)
    precondition(DJMatch(reference: g, rate: 1, incoming: DJGrid(bpm: 155, anchor: 0)!) == nil)
    var catalog = DJCatalog()
    catalog.save(DJRecord(id: 1, fingerprint: "a", head: g, tail: g, key: "Am", genre: "test"))
    catalog.save(DJRecord(id: 2, fingerprint: "b", head: h, tail: h, key: "C", genre: "test"))
    precondition(catalog[1]?.key == "8A" && catalog[2]?.key == "8B")
    catalog.log(1, 4)
    precondition(catalog.ranked([1, 3, 4, 3, 2, 9], after: 1, excluding: [9]) == [2, 4, 3])
    catalog.save(DJRecord(id: 2, fingerprint: "c", head: nil, tail: nil))
    precondition(catalog[2]?.start == nil && catalog[2]?.fingerprint == "c")
    for i in 3...257 { catalog.save(DJRecord(id: i, fingerprint: String(i), head: nil, tail: nil)) }
    precondition(catalog[1] == nil && catalog[2] != nil && catalog[257] != nil)
    print(
      "PASS: Camelot, pairing history, stable unknowns, deduplication, replacement and eviction")
    let m = DJMixer()!
    precondition(m.mount(0, a) && m.mount(1, b))
    precondition(!m.mount(0, a))
    let t = DJTransition(out: g, rate: 1, time: 0, duration: 22, incoming: h, nextDuration: 22)
    precondition(t.matched && abs(t.rate - 0.96) < 0.001)
    let laneA = DJWaveWindow(center: g.anchor, rate: 1)
    let laneB = DJWaveWindow(center: h.anchor, rate: t.rate)
    for i in 0...8 {
      let a = laneA.fraction(at: g.anchor + Double(i) * g.period)
      let b = laneB.fraction(at: h.anchor + Double(i) * h.period)
      precondition(
        abs(a - b) < 1e-5 && abs(laneB.time(at: b) - h.anchor - Double(i) * h.period) < 1e-5)
    }
    precondition(laneA.binRange(from: 0, through: 0.1, count: 200) == nil)
    precondition(laneA.binRange(from: 0, through: 1, count: 200) == 0..<200)
    print("PASS: 120/125 BPM waveform overlay aligned on the common output timeline")
    m.set(.play(true))
    m.set(.schedule(t))
    render(m, Int(t.start * 44100) - 20)
    precondition(!m.snapshot.b.playing)
    render(m, 44120)
    let mid = m.snapshot
    precondition(mid.blending && abs(mid.b.time - h.anchor - mid.b.rate) < 0.0001)
    precondition(m.set(.retireIdle(expectedHandoffs: 0), on: 1))
    m.set(.pause(true))
    precondition(render(m, 22050).allSatisfy { $0 == 0 } && m.snapshot.b.time == mid.b.time)
    precondition(m.snapshot.blending && m.snapshot.b.loaded && m.snapshot.b.retireRequests == 1)
    m.set(.pause(false))
    let mix = render(m, 6 * hz)
    for tick in 1...11 {
      let i = tick * hz / 2
      precondition(mix[(i - 240)..<(i + 620)].max()! > 0.32)
    }
    render(m, 2 * hz)
    let next = m.snapshot
    precondition(next.handoffs == 1 && next.dominant == 1 && !next.a.playing && next.b.playing)
    precondition(m.set(.retireIdle(expectedHandoffs: 0), on: 0))
    render(m, 128)
    precondition(m.snapshot.a.loaded && m.snapshot.a.retireRequests == 1)
    precondition(m.mount(0, c))
    let second = DJTransition(
      out: h, rate: next.b.rate, time: next.b.time, duration: 22, incoming: k, nextDuration: 22)
    precondition(second.matched)
    m.set(.schedule(second), on: 1)
    render(m, 14 * hz)
    precondition(m.snapshot.handoffs == 2 && m.snapshot.a.playing && !m.snapshot.b.playing)
    print("PASS: three tracks, timed starts, pause/resume and two PCM crossfades")
    precondition(m.set(.retireIdle(expectedHandoffs: 2), on: 1))
    render(m, 128)
    precondition(!m.snapshot.b.loaded && m.snapshot.b.retireRequests == 2 && m.snapshot.a.playing)
    print("PASS: retirement rejects active transitions and stale handoffs, releases only idle PCM")
    let f = DJMixer()!
    precondition(f.mount(0, tone(440)) && f.mount(1, tone(880)))
    let plain = DJTransition(
      out: nil, rate: 1, time: 0, duration: 4, incoming: nil, nextDuration: 4)
    precondition(!plain.matched)
    f.set(.play(true))
    f.set(.schedule(plain))
    f.set(.cancel)
    render(f, 500)
    precondition(!f.snapshot.armed)
    f.set(.schedule(plain))
    render(f, 4 * hz)
    precondition(f.snapshot.handoffs == 1 && f.snapshot.b.playing)
    f.set(.seek(0.1), on: 1)
    f.set(.speed(1.08), on: 1)
    let samples = render(f, 2 * hz)
    let crossings = (hz / 2..<(hz + hz / 2)).filter { samples[$0] < 0 && samples[$0 + 1] >= 0 }
      .count
    print("880 Hz at +8%, measured", crossings, "Hz", f.snapshot.b.time, "s")
    precondition(abs(crossings - 880) <= 2 && abs(f.snapshot.b.time - 2.26) < 1e-6)
    f.set(.align(h, g, DJMatch(reference: h, rate: 1, incoming: g)!), on: 0)
    f.set(.speed(1), on: 1)
    f.set(.align(h, g, DJMatch(reference: h, rate: 1, incoming: g)!), on: 0)
    render(f, 200)
    let phase = (f.snapshot.a.time - g.anchor) / g.bar - (f.snapshot.b.time - h.anchor) / h.bar
    precondition(abs(phase - phase.rounded()) < 1e-5)
    f.set(.loop(0.2, 2.2), on: 1)
    f.set(.seek(0.2), on: 1)
    f.set(.loop(0.2, 2.2), on: 1)
    render(f, 2 * hz + 2000)
    precondition(abs(f.snapshot.b.time - 0.2 - 2000.0 / 44100) < 0.0001)
    f.set(.play(false), on: 1)
    f.set(.scratch(true, 0.05), on: 1)
    let backward = render(f, 1024)
    precondition(f.snapshot.b.scratching && f.snapshot.b.loopEnd == 0)
    precondition(f.snapshot.b.time < 0.2 && backward.map(abs).max()! > 0.2)
    f.set(.scratch(true, 0.8), on: 1)
    let forward = render(f, 2048)
    precondition(f.snapshot.b.time > 0.25 && forward.map(abs).max()! > 0.2)
    f.set(.scratch(false, 0.8), on: 1)
    render(f, 256)
    precondition(!f.snapshot.b.playing && abs(f.snapshot.b.time - 0.8) < 0.0001)
    f.set(.play(true), on: 1)
    f.set(.cross(0.5))
    var strip = DJStrip()
    strip.gain = 9
    strip.mid = 9
    strip.low = 9
    strip.high = 9
    f.set(.mix(strip))
    f.set(.mix(strip), on: 1)
    let full = render(f, hz)
    precondition(full.map(abs).max()! > 0.95)
    strip.fader = 0
    f.set(.mix(strip))
    f.set(.mix(strip), on: 1)
    precondition(render(f, 8000).suffix(1024).map(abs).max()! < 0.001)
    print(
      "PASS: sequential fallback, cancel, SYNC, loop, seek, signed scratch, faders and stereo peak protection"
    )
  }
}
