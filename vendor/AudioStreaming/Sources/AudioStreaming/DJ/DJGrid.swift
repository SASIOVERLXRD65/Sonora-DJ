import Foundation

public struct DJGrid: Codable, Equatable, Sendable {
  public enum Evidence: String, Codable, Sendable { case beatNet, transient, periodicity, manual }
  public let bpm: Double
  public let anchor: Double
  public let confidence: Double
  public let hasDownbeat: Bool
  public let evidence: Evidence
  public var period: Double { 60 / bpm }
  public var bar: Double { 4 * period }
  public var reliable: Bool { confidence >= 0.72 && hasDownbeat && (45...220).contains(bpm) }

  public init?(
    bpm: Double, anchor: Double, confidence: Double = 1,
    downbeat: Bool = true, evidence: Evidence = .manual
  ) {
    guard (45...220).contains(bpm), anchor.isFinite, anchor >= 0,
      (0...1).contains(confidence)
    else { return nil }
    self.bpm = bpm
    self.anchor = anchor
    self.confidence = confidence
    hasDownbeat = downbeat
    self.evidence = evidence
  }

  public func nextBar(at time: Double) -> Double {
    anchor + ceil((time - anchor) / bar - 1e-8) * bar
  }

  public struct Model: Sendable {
    let bpm, confidence: Double
    let beats, downbeats: [Double]
    public init(bpm: Double, confidence: Double, beats: [Double], downbeats: [Double]) {
      self.bpm = bpm
      self.confidence = confidence
      self.beats = beats
      self.downbeats = downbeats
    }
  }

  // Inputs are *observations*, never the decoder's extrapolated 4/4 ticks.
  // Use actual local maxima in the 50 Hz activations, including missed beats.
  public static func observations(
    bpm: Double, confidence: Double, beat: [Float], down: [Float], offset: Double, duration: Double
  ) -> Model {
    func maxima(_ signal: [Float], floor: Float, separation: Int) -> [Double] {
      let a = signal.prefix(max(0, Int(ceil(duration * 50)))).map {
        $0.isFinite ? max(0, $0) : 0
      }
      guard a.count >= 3 else { return [] }
      let mean = a.reduce(0, +) / Float(a.count)
      let threshold = max(floor, mean * 1.6, (a.max() ?? 0) * 0.16)
      var indices = [Int]()
      for i in 1..<(a.count - 1) where a[i] >= threshold && a[i] > a[i - 1] && a[i] >= a[i + 1] {
        if let j = indices.last, i - j < separation {
          if a[i] > a[j] { indices[indices.count - 1] = i }
        } else {
          indices.append(i)
        }
      }
      return indices.map { offset + Double($0) / 50 }
    }
    return Model(
      bpm: bpm, confidence: confidence,
      beats: maxima(beat, floor: 0.09, separation: 10),
      downbeats: maxima(down, floor: 0.15, separation: 20))
  }

  public static func measure(
    _ envelope: [Float], tail: Bool, model: Model?,
    samples: [Float] = []
  ) -> DJGrid? {
    let start = tail ? max(0, envelope.count - 6400) : 0
    let window = envelope.dropFirst(start).prefix(6400)
    guard window.count >= 600, window.contains(where: { $0.isFinite && $0 > 0.005 }) else {
      return nil
    }
    let direct = fit(envelope, tail: tail, model: model)
    if direct?.reliable == true { return direct }
    let offset = Double(start) / 200
    // A mastered track can have an almost flat peak envelope. Fit model events
    // independently. Unit impulses deliberately carry no accent information.
    if let m = model, (0.21...1).contains(m.confidence), (45...220).contains(m.bpm) {
      var events = [Float](repeating: 0, count: window.count)
      let local = Model(
        bpm: m.bpm, confidence: m.confidence,
        beats: m.beats.map { $0 - offset }, downbeats: m.downbeats.map { $0 - offset })
      for t in local.beats where (0..<32).contains(t) {
        let i = Int((t * 200).rounded())
        if events.indices.contains(i) { events[i] = 1 }
      }
      if let g = fit(events, tail: false, model: local) {
        let ratio = g.bpm / m.bpm
        let consistent = abs(ratio - 1) < 0.05
        let metrical = consistent || abs(ratio - 2) < 0.08 || abs(ratio - 0.5) < 0.025
        if metrical {
          let confidence = min(g.confidence, 0.45 + 0.75 * m.confidence)
          let agrees = direct.map { abs($0.bpm / g.bpm - 1) < 0.04 || $0.confidence < 0.72 } ?? true
          if let observed = DJGrid(
            bpm: g.bpm, anchor: offset + g.anchor,
            confidence: confidence, downbeat: consistent && agrees && g.hasDownbeat,
            evidence: .beatNet), observed.reliable || confidence > (direct?.confidence ?? 0)
          {
            return observed
          }
        }
      }
    }
    if let direct { return direct }
    return periodicity(samples, offset: offset)
  }

  // Independent tempo-only fallback for compressed / syncopated material.
  // Log-energy changes in two bands ignore sustained levels. Measure repeat
  // strength, never promote a correlation lag to a bar or a sync trigger.
  private static func periodicity(_ samples: [Float], offset: Double) -> DJGrid? {
    let n = min(samples.count * 100 / 22050, 3200)
    guard n >= 600 else { return nil }
    var flux = [Double](repeating: 0, count: n)
    var low = 0.0
    var previousLow = 0.0
    var previousHigh = 0.0
    for i in 0..<n {
      var bass = 0.0
      var high = 0.0
      for j in (i * 441 / 2)..<((i + 1) * 441 / 2) {
        let sample = Double(samples[j])
        guard sample.isFinite else { return nil }
        low += 0.044 * (sample - low)
        bass += low * low
        high += (sample - low) * (sample - low)
      }
      let a = log1p(bass * 50)
      let b = log1p(high * 50)
      flux[i] = min(3, max(0, a - previousLow - 0.08) + 0.65 * max(0, b - previousHigh - 0.08))
      previousLow = a
      previousHigh = b
    }
    guard flux.filter({ $0 > 0.12 }).count >= 8 else { return nil }
    let mean = flux.reduce(0, +) / Double(n)
    var v = [Double](repeating: 0, count: n)
    for i in 1..<(n - 1) {
      v[i] = (flux[i - 1] + 2 * flux[i] + flux[i + 1]) / 4 - mean
    }
    var correlation = [Double](repeating: 0, count: 270)
    for lag in 26..<270 {
      var xy = 0.0
      var xx = 0.0
      var yy = 0.0
      for i in lag..<n {
        let x = v[i]
        let y = v[i - lag]
        xy += x * y
        xx += x * x
        yy += y * y
      }
      correlation[lag] = xy / max(1e-8, sqrt(xx * yy))
    }
    var best = 0
    var score = 0.0
    for lag in 27...133 where lag * 7 < n {
      let c = correlation[lag]
      guard c >= 0.16, c >= correlation[lag - 1], c > correlation[lag + 1] else { continue }
      let twice = max(correlation[lag * 2 - 1], correlation[lag * 2], correlation[lag * 2 + 1])
      let value = c + 0.34 * max(0, twice) - Double(lag) * 0.0005
      if value > score {
        best = lag
        score = value
      }
    }
    guard best > 0, score > 0.22, let peak = flux.indices.max(by: { flux[$0] < flux[$1] }) else {
      return nil
    }
    let left = correlation[best - 1]
    let right = correlation[best + 1]
    let mid = correlation[best]
    let refined = Double(best) + 0.5 * (right - left) / max(1e-8, 2 * mid - left - right)
    return DJGrid(
      bpm: 6000 / refined, anchor: offset + Double(peak) / 100,
      confidence: min(0.70, mid), downbeat: false, evidence: .periodicity)
  }

  // Energy peaks use exact 5 ms bins. Fit local head and tail separately so a
  // tempo change in the middle cannot turn a track-wide average into a cue.
  private static func fit(_ envelope: [Float], tail: Bool, model: Model?) -> DJGrid? {
    let start = tail ? max(0, envelope.count - 6400) : 0
    let end = min(start + 6400, envelope.count)
    guard end - start >= 600 else { return nil }
    var rises = [Double]()
    var last = 0.0
    for i in start..<end {
      let x = envelope[i].isFinite ? Double(envelope[i]) : 0
      rises.append(max(0, x - last * 1.15))
      last = last * 0.65 + x * 0.35
    }
    let threshold = max(
      0.005, (rises.max() ?? 0) * 0.115, rises.reduce(0, +) / Double(rises.count) * 2.5)
    var peaks = [Int]()
    for i in rises.indices where rises[i] >= threshold {
      if let prev = peaks.last, i - prev < 24 {
        if rises[i] > rises[prev] { peaks[peaks.count - 1] = i }
      } else {
        peaks.append(i)
      }
    }
    guard peaks.count >= 8, let first = peaks.first, let final = peaks.last, final - first >= 530
    else { return nil }
    let supported = model.flatMap { m -> Model? in
      guard (0.21...1).contains(m.confidence), (45...220).contains(m.bpm) else { return nil }
      let beats = m.beats.filter { $0 >= Double(start) / 200 && $0 < Double(end) / 200 }
      return beats.count >= 8 ? m : nil
    }
    var best = 0.0
    var step = 0.0
    var phase = 0.0
    // Count covered transients AND occupied ticks. Neither half-speed nor
    // double-speed gets free credit from a high autocorrelation harmonic.
    let seeds = Array(peaks.prefix(4)) + Array(peaks.sorted { rises[$0] > rises[$1] }.prefix(3))
    for q in 200...840 {
      let delta = 48000 / Double(q)
      let slots = Double(final - first) / delta + 1
      let modelFit = supported.map { abs($0.bpm - Double(q) / 4) / $0.bpm < 0.035 } ?? false
      for seed in seeds {
        var n = 0
        var prev = -100000
        for i in peaks {
          let pos = Double(i - seed) / delta
          let tick = Int(pos.rounded())
          if abs(pos - Double(tick)) <= min(0.11, 8 / delta), tick != prev {
            n += 1
            prev = tick
          }
        }
        let precision = Double(n) / Double(peaks.count)
        let occupancy = min(1, Double(n) / slots)
        let score = 0.48 * precision + 0.52 * occupancy + (modelFit ? 0.09 : 0)
        if score > best {
          best = score
          step = delta
          phase = Double(seed)
        }
      }
    }
    guard best >= 0.60 else { return nil }
    // Least-squares refinement prevents a 0.25 BPM scan step drifting over a phrase.
    for _ in 0..<2 {
      var a = 0.0
      var b = 0.0
      var c = 0.0
      var d = 0.0
      var n = 0.0
      for i in peaks {
        let t = Double(i)
        let k = ((t - phase) / step).rounded()
        guard abs(t - phase - k * step) <= min(9, 0.12 * step) else { continue }
        n += 1
        a += k
        b += t
        c += k * k
        d += k * t
      }
      guard n >= 8, n * c - a * a > 0 else { return nil }
      step = (n * d - a * b) / (n * c - a * a)
      phase = (b - step * a) / n
    }
    guard step > 0 && step.isFinite else { return nil }
    phase += ((Double(first) - phase) / step).rounded() * step
    var energy = [Double](repeating: 0, count: 4)
    var counts = [Int](repeating: 0, count: 4)
    var hits = 0
    var error = 0.0
    for i in peaks {
      let tick = ((Double(i) - phase) / step).rounded()
      let residual = abs(Double(i) - phase - tick * step)
      if residual <= min(9, 0.12 * step) {
        let k = (Int(tick) % 4 + 4) % 4
        energy[k] += rises[i]
        counts[k] += 1
        hits += 1
        error += residual
      }
    }
    guard hits >= 8 else { return nil }
    let fit = min(1, Double(hits) / (Double(final - first) / step + 1))
    let quality =
      min(1, 0.5 * fit + 0.5 * Double(hits) / Double(peaks.count))
      * max(0, 1 - error / Double(hits) / 20)
    guard quality >= 0.55 else { return nil }
    for k in 0...3 { energy[k] /= Double(max(1, counts[k])) }
    let accent = energy.indices.sorted { energy[$0] > energy[$1] }
    var index = accent[0]
    var down = counts[index] >= 3 && energy[index] > 1.45 * energy[accent[1]]
    var evidence = Evidence.transient
    if let m = supported, abs(m.bpm * step / 12000 - 1) < 0.05 {
      var votes = [Int](repeating: 0, count: 4)
      for time in m.downbeats where time >= Double(start) / 200 && time < Double(end) / 200 {
        let pos = (time * 200 - Double(start) - phase) / step
        if abs(pos - pos.rounded()) < 0.16 { votes[(Int(pos.rounded()) % 4 + 4) % 4] += 1 }
      }
      if let k = votes.indices.max(by: { votes[$0] < votes[$1] }),
        votes[k] >= 3, votes[k] * 4 >= votes.reduce(0, +) * 3
      {
        if down && index != k {
          down = false
        } else {
          index = k
          down = true
          evidence = .beatNet
        }
      }
    }
    let anchor = max(0, (Double(start) + phase + (down ? Double(index) * step : 0)) / 200)
    return DJGrid(
      bpm: 12000 / step, anchor: anchor, confidence: quality, downbeat: down, evidence: evidence)
  }
}

public struct DJMatch: Sendable {
  public let rate: Double
  public let effectiveBar: Double
  public let multiple: Double
  public init?(reference: DJGrid, rate: Double, incoming: DJGrid) {
    guard reference.reliable, incoming.reliable, (0.92...1.08).contains(rate) else { return nil }
    let base = reference.bpm * rate / incoming.bpm
    let factor = [1.0, 0.5, 2.0].min { abs(base * $0 - 1) < abs(base * $1 - 1) }!
    guard (0.92...1.08).contains(base * factor) else { return nil }
    self.rate = base * factor
    effectiveBar = incoming.bar * factor
    multiple = factor
  }
}

public struct DJTransition: Equatable, Sendable {
  public let start, cue, rate, overlap: Double
  public var matched: Bool { overlap > 0 }
  public init(
    out: DJGrid?, rate: Double, time: Double, duration: Double,
    incoming: DJGrid?, nextDuration: Double
  ) {
    if let out, let incoming, let match = DJMatch(reference: out, rate: rate, incoming: incoming) {
      let first = incoming.anchor
      for bars in [4, 2, 1] {
        let span = out.bar * Double(bars)
        let t = out.nextBar(at: duration - span - 0.2) - out.bar
        guard t > time + rate * 0.4, t >= duration - 32, t >= 0,
          first >= 0, first + span / rate * match.rate + 0.5 < nextDuration
        else { continue }
        start = t
        cue = first
        self.rate = match.rate
        overlap = span / rate
        return
      }
    }
    start = duration
    cue = 0
    self.rate = 1
    overlap = 0
  }
}

// Both lanes span ten seconds of *output*, even when their source tempos differ.
// Positions, wave bins, cue points and loop bounds remain in source seconds.
public struct DJWaveWindow: Sendable {
  public let center: Double
  public let span: Double
  public init(center: Double, rate: Double) {
    self.center = center.isFinite ? max(0, center) : 0
    self.span = 10 * ((0.92...1.08).contains(rate) ? rate : 1)
  }
  public func time(at fraction: Double) -> Double { center + (fraction - 0.5) * span }
  public func fraction(at time: Double) -> Double { 0.5 + (time - center) / span }
  public func binRange(from left: Double, through right: Double, count: Int) -> Range<Int>? {
    let lower = max(0, floor(time(at: left) * 200))
    let upper = min(Double(count), ceil(time(at: right) * 200))
    guard lower < upper else { return nil }
    return Int(lower)..<Int(upper)
  }
}
