#if canImport(MeloDJ)
  import Foundation
  import MeloDJ

  // Filled by one decoder, then handed to a single mixer exactly once.
  public final class DJBuffer {
    fileprivate var storage: OpaquePointer?
    public private(set) var frames = 0
    public var duration: Double { Double(frames) / 44100 }

    public init?(reserving frames: Int = 0) {
      guard (0...44100 * 600).contains(frames) else { return nil }
      storage = dj_pcm()
      if frames > 0 && dj_reserve(storage, Int32(frames)) == 0 { return nil }
      if storage == nil { return nil }
    }
    private init(_ pointer: OpaquePointer, frames: Int) {
      storage = pointer
      self.frames = frames
    }
    // Seals the decoded sample array and returns a separately mountable handle.
    public func sharedCopy() -> DJBuffer? {
      guard let pointer = dj_share(storage) else { return nil }
      return DJBuffer(pointer, frames: frames)
    }
    deinit { dj_dispose(storage) }
    public func append(_ stereo: UnsafeBufferPointer<Int16>) -> Bool {
      guard let storage, stereo.count % 2 == 0, stereo.count <= 2 * 44100 * 600,
        dj_append(storage, stereo.baseAddress, Int32(stereo.count / 2)) != 0
      else { return false }
      frames += stereo.count / 2
      return true
    }
    public func beatWindow(tail: Bool) -> [Float] {
      beatWindow(startFrame: tail ? max(0, frames - 32 * 44100) : 0)
    }
    public func beatWindow(startFrame start: Int) -> [Float] {
      guard start >= 0 && start < frames else { return [] }
      let count = min(32 * 22050, (frames - start + 1) / 2)
      guard let storage, count > 0 else { return [] }
      var samples = [Float](repeating: 0, count: count)
      guard dj_beat_window(storage, Int32(start), &samples, Int32(count)) != 0 else { return [] }
      return samples
    }
    public func waveform() -> [Float] {
      var samples = [Float](repeating: 0, count: (frames * 2 + 440) / 441)
      let count = Int32(samples.count)
      guard let storage, dj_envelope(storage, &samples, count) != 0 else { return [] }
      return samples
    }
  }

  public struct DJPosition: Sendable, Equatable {
    public let time, rate, loopStart, loopEnd: Double
    public let left, right: Float
    public let playing, ended, loaded, scratching: Bool
    public let retireRequests: UInt32
    fileprivate init(_ c: DJChannel) {
      time = c.time
      rate = c.rate
      loopStart = c.loopStart
      loopEnd = c.loopEnd
      scratching = c.scratching != 0
      left = c.peakL
      right = c.peakR
      playing = c.playing != 0
      ended = c.ended != 0
      loaded = c.loaded != 0
      retireRequests = c.retireRequests
    }
  }

  public struct DJSnapshot: Sendable, Equatable {
    public let a, b: DJPosition
    public let cross, peak: Float
    public let dominant, handoffs: Int
    public let armed, blending: Bool
    public subscript(side: Int) -> DJPosition { side == 0 ? a : b }
    fileprivate init(_ s: DJReadout) {
      a = DJPosition(s.a)
      b = DJPosition(s.b)
      cross = s.cross
      peak = s.peak
      dominant = Int(s.dominant)
      handoffs = Int(s.handoffs)
      armed = s.armed != 0
      blending = s.blending != 0
    }
  }

  public struct DJStrip: Sendable {
    public var gain: Float = 0, low: Float = 0, mid: Float = 0, high: Float = 0, filter: Float = 0,
      fader: Float = 1
    public init() {}
  }

  // Exactly one main-actor producer and one AVAudioSourceNode consumer.
  // The node captures the mixer so destruction cannot race an in-flight render.
  public final class DJMixer: @unchecked Sendable {
    private let handle: OpaquePointer
    public init?() {
      guard let h = dj_create() else { return nil }
      handle = h
    }
    deinit { dj_destroy(handle) }
    public func render(
      _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int32
    ) {
      dj_render(handle, left, right, frames)
    }
    @MainActor public var snapshot: DJSnapshot { DJSnapshot(dj_read(handle)) }
    @MainActor public func mount(_ side: Int, _ buffer: DJBuffer, at time: Double = 0) -> Bool {
      guard let ptr = buffer.storage, dj_mount(handle, Int32(side), ptr, time) != 0 else {
        return false
      }
      buffer.storage = nil
      return true
    }
    public enum Action: Sendable {
      case retireIdle(expectedHandoffs: Int)
      case play(Bool)
      case seek(Double)
      case speed(Double)
      case scratch(Bool, Double)
      case loop(Double, Double)
      case mix(DJStrip)
      case cross(Float)
      case pause(Bool)
      case cancel
      case align(DJGrid, DJGrid, DJMatch)
      case schedule(DJTransition)
    }
    @MainActor @discardableResult public func set(_ action: Action, on side: Int = 0) -> Bool {
      let p = handle
      let s = Int32(side)
      let result: Int32
      switch action {
      case .retireIdle(let count): result = dj_retire_idle(p, s, Int32(count))
      case .play(let x): result = dj_play(p, s, x ? 1 : 0)
      case .seek(let t): result = dj_seek(p, s, t)
      case .speed(let x): result = dj_speed(p, s, x)
      case .scratch(let touch, let x): result = dj_scratch(p, s, touch ? 1 : 0, x)
      case .loop(let a, let b): result = dj_loop(p, s, a, b)
      case .mix(let m): result = dj_strip(p, s, m.gain, m.low, m.mid, m.high, m.filter, m.fader)
      case .cross(let x): result = dj_cross(p, x)
      case .pause(let x): result = dj_pause(p, x ? 1 : 0)
      case .cancel: result = dj_cancel(p)
      case .align(let a, let b, let match):
        result = dj_align(p, s, a.anchor, a.bar, b.anchor, match.effectiveBar)
      case .schedule(let t): result = dj_plan(p, s, t.start, t.cue, t.rate, t.overlap)
      }
      return result != 0
    }
  }
#endif
