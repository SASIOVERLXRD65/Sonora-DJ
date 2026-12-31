#if DEBUG && targetEnvironment(simulator)
  // Generated, non-musical PCM only. No web requests, user files or stored auth.
  import AVFoundation
  import Foundation

  @MainActor private struct FixtureCollection: FavoritesSource {
    func account() async throws -> Int { 1 }
    func likes(_ uid: Int) async throws -> [Int] { [101, 102, 103, 104, 105] }
    func details(_ ids: [Int]) async throws -> [Favorite] {
      ids.map { Favorite(id: $0, name: "Pulse \($0)", ar: [.init(name: "Signal test")]) }
    }
  }

  extension CloudLibrary {
    func provideTestCollection() async {
      guard ProcessInfo.processInfo.arguments.contains("-synthetic-crate") else { return }
      busy = true
      defer { busy = false }
      do {
        try await pages.start(FixtureCollection())
        let urls = try await Task.detached {
          try [101, 102, 103].map { try Self.makeSignal($0) }
        }.value
        for (i, url) in urls.enumerated() { files[101 + i] = url }
        // A deliberately missing local file exercises rollback at the decoder boundary.
        files[105] = FileManager.default.temporaryDirectory.appendingPathComponent(
          "missing-fixture.wav")
      } catch { message = error.localizedDescription }
    }

    private nonisolated static func makeSignal(_ id: Int) throws -> URL {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-\(id).wav")
      let file = try AVAudioFile(
        forWriting: url,
        settings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 2,
          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsBigEndianKey: false,
        ])
      let period = 44100 * 60 / (120 + (id - 101) * 5)
      guard
        let pcm = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(period)),
        let channels = pcm.floatChannelData
      else { throw CocoaError(.fileWriteUnknown) }
      pcm.frameLength = pcm.frameCapacity
      for c in 0..<2 {
        for j in 0..<period {
          channels[c][j] =
            j < 600 ? Float(0.04 * sin(Double(j) * 0.12) * sin(Double(j) * Double.pi / 600)) : 0
        }
      }
      for _ in 0..<160 { try file.write(from: pcm) }
      return url
    }
  }
#endif
