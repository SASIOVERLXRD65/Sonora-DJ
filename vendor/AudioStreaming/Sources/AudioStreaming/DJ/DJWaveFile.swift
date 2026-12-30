#if canImport(MeloDJ)
  import Foundation

  /// A direct path for ordinary stereo 16-bit 44.1 kHz RIFF files. Other
  /// encodings go through the platform decoder. Never assume a 44-byte header.
  public enum DJWaveFile {
    public enum ReadError: Error { case malformed, duration }

    public static func read(
      _ url: URL, check: () throws -> Void, consume: (Data, Int, Int) -> Void
    ) throws -> DJBuffer? {
      try check()
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      let size = try file.seekToEnd()
      try file.seek(toOffset: 0)
      func read(_ count: Int) throws -> Data {
        try check()
        var data = Data()
        while data.count < count {
          guard let block = try file.read(upToCount: count - data.count), !block.isEmpty else {
            throw ReadError.malformed
          }
          data.append(block)
        }
        return data
      }
      func number(_ data: Data, _ offset: Int, _ bytes: Int = 4) -> Int {
        var value = 0
        for i in 0..<bytes { value |= Int(data[offset + i]) << (8 * i) }
        return value
      }
      guard size >= 12 else { return nil }
      let header = try read(12)
      guard header.prefix(4).elementsEqual("RIFF".utf8), header.suffix(4).elementsEqual("WAVE".utf8)
      else { return nil }
      let limit = number(header, 4) + 8
      guard limit >= 12, limit <= size else { throw ReadError.malformed }
      var offset = 12
      var payload: (offset: Int, length: Int)?
      var supported = false
      var chunks = 0
      while offset + 8 <= limit {
        chunks += 1
        guard chunks <= 4096 else { throw ReadError.malformed }
        try file.seek(toOffset: UInt64(offset))
        let part = try read(8)
        let length = number(part, 4)
        offset += 8
        guard length <= limit - offset else { throw ReadError.malformed }
        if part.prefix(4).elementsEqual("fmt ".utf8) {
          guard length >= 16, !supported else { throw ReadError.malformed }
          let fmt = try read(16)
          guard number(fmt, 0, 2) == 1, number(fmt, 2, 2) == 2, number(fmt, 4) == 44100,
            number(fmt, 14, 2) == 16
          else { return nil }
          guard number(fmt, 8) == 176400, number(fmt, 12, 2) == 4 else { throw ReadError.malformed }
          supported = true
        } else if part.prefix(4).elementsEqual("data".utf8) {
          if payload != nil { return nil }
          payload = (offset, length)
        }
        offset += length + (length & 1)
      }
      guard supported, let payload, payload.length % 4 == 0 else { throw ReadError.malformed }
      let frames = payload.length / 4
      guard (44100 * 3...44100 * 600).contains(frames) else { throw ReadError.duration }
      guard let pcm = DJBuffer(reserving: frames) else { throw ReadError.malformed }
      try file.seek(toOffset: UInt64(payload.offset))
      var samples = [Int16](repeating: 0, count: 32768)
      while pcm.frames < frames {
        let block = try read(min(65536, (frames - pcm.frames) * 4))
        let copied = samples.withUnsafeMutableBytes { block.copyBytes(to: $0) }
        guard copied == block.count,
          samples.withUnsafeBufferPointer({
            pcm.append(UnsafeBufferPointer(rebasing: $0[..<(copied / 2)]))
          })
        else { throw ReadError.malformed }
        consume(block, pcm.frames, frames)
      }
      try check()
      return pcm
    }
  }
#endif
