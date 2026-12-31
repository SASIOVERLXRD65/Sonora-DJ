import AudioStreaming
import Foundation

@MainActor final class Fake: FavoritesSource {
  var fail = false
  var invalidate: (() -> Void)?
  var uid = 11
  func account() async throws -> Int { uid }
  func likes(_ uid: Int) async throws -> [Int] { Array(1...1366) + [1, 2, 0] }
  func details(_ ids: [Int]) async throws -> [Favorite] {
    if fail { throw LibraryError.page }
    invalidate?()
    return ids.reversed().map { Favorite(id: $0, name: "pulse", ar: nil) }
  }
}

@main struct ImportChecks {
  @MainActor static func main() async throws {
    let waiting = try QRApproval.session(code: 802, body: nil, header: "")
    let approved = try QRApproval.session(code: 803, body: "", header: "MUSIC_U=synthetic")
    precondition(waiting == nil && approved != nil)
    do { _ = try QRApproval.session(code: 800, body: nil, header: ""); fatalError() } catch LibraryError.expired {}
    do { _ = try QRApproval.session(code: 803, body: nil, header: ""); fatalError() } catch LibraryError.login {}
    print("PASS: mock QR waiting, approval, expiry and missing session")
    let fake = Fake()
    let pages = FavoritePages()
    fake.uid = 0
    do {
      try await pages.start(fake)
      fatalError()
    } catch LibraryError.login {}
    fake.uid = 11
    try await pages.start(fake)
    fake.fail = true
    do {
      try await pages.next(fake)
      fatalError()
    } catch LibraryError.page {}
    precondition(pages.offset == 100)
    fake.fail = false
    while pages.more { try await pages.next(fake) }
    precondition(pages.rows.map(\.id) == Array(1...1366))
    fake.invalidate = { pages.reset() }
    do {
      try await pages.start(fake)
      fatalError()
    } catch is CancellationError {}
    precondition(pages.uid == nil && pages.rows.isEmpty)
    print("PASS: invalid account, 1366 ordered unique likes, 14 pages, retry, stale response")
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let mixer = DJMixer()!
    for (side, name) in ["01-Pulse-120.wav", "02-Pulse-125.wav"].enumerated() {
      let file = try StagedAudio.copy(dir.appendingPathComponent(name))
      defer { try? FileManager.default.removeItem(at: file) }
      let buffer = try DJWaveFile.read(file, check: {}, consume: { _, _, _ in })!
      precondition(mixer.mount(side, buffer))
      precondition(mixer.set(.play(true), on: side))
    }
    var l = [Float](repeating: 0, count: 512)
    var r = l
    mixer.render(&l, &r, frames: 512)
    let before = mixer.snapshot
    let task = Task { @MainActor in
      try StagedAudio.copy(dir.appendingPathComponent("03-Pulse-118.wav"))
    }
    task.cancel()
    do {
      _ = try await task.value
      fatalError()
    } catch is CancellationError {}
    do {
      _ = try StagedAudio.copy(dir.appendingPathComponent("missing.wav"))
      fatalError()
    } catch {}
    mixer.render(&l, &r, frames: 512)
    for side in 0...1 {
      precondition(mixer.snapshot[side].playing && mixer.snapshot[side].time > before[side].time)
    }
    print(
      "PASS: staged two files, WAV decode, A+B mount, cancellation and missing file preserve both clocks"
    )
  }
}
