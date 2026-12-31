import AudioStreaming
import Foundation
#if canImport(CoreGraphics)
  import CoreGraphics
#endif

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
  @MainActor static func checkDrop(_ dir: URL) throws {
    let mixer = DJMixer()!
    let a = CrateItem(
      Favorite(id: 1, name: "first", ar: nil), file: dir.appendingPathComponent("01-Pulse-120.wav"))
    let b = CrateItem(local: dir.appendingPathComponent("02-Pulse-125.wav"))
    let replacement = CrateItem(local: dir.appendingPathComponent("03-Pulse-118.wav"))
    let unlinked = CrateItem(Favorite(id: 2, name: "unlinked", ar: nil), file: nil)
    let aID = UUID()
    let bID = UUID()
    var drag = DeckDrop()
    drag.frames = [
      0: CGRect(x: 20, y: 80, width: 140, height: 140),
      1: CGRect(x: 180, y: 80, width: 140, height: 140),
    ]
    let first = CGPoint(x: 90, y: 150)
    let second = CGPoint(x: 250, y: 150)
    drag.begin(aID, a, at: CGPoint(x: 0, y: 400))
    drag.begin(bID, b, at: CGPoint(x: 320, y: 430))
    precondition(drag.proximity(0) == 0 && drag.proximity(1) == 0)
    drag.move(aID, to: CGPoint(x: 90, y: 70))
    precondition(drag.proximity(0) > 0 && drag.proximity(0) < 1)
    drag.move(aID, to: first)
    drag.move(bID, to: second)
    precondition(drag.proximity(0) == 1 && drag.proximity(1) == 1)
    let bDrop = drag.release(bID, at: second)!
    precondition(bDrop.1 == 1 && bDrop.0 == b && drag.contacts[aID]?.point == first)
    precondition(drag.release(bID, at: first) == nil)
    let aDrop = drag.release(aID, at: first)!
    precondition(aDrop.1 == 0 && aDrop.0 == a)
    drag.cancelAll()
    func mount(_ pair: (CrateItem, Int)) throws {
      let (item, side) = pair
      let file = try DropBlock.validate(
        item, current: item.file, busy: false, playing: mixer.snapshot[side].playing)
      let copy = try StagedAudio.copy(file)
      defer { try? FileManager.default.removeItem(at: copy) }
      guard let pcm = try DJWaveFile.read(copy, check: {}, consume: { _, _, _ in }) else {
        fatalError()
      }
      precondition(mixer.mount(side, pcm))
    }
    try mount(aDrop)
    try mount(bDrop)
    precondition(mixer.set(.play(true), on: 1))
    var l = [Float](repeating: 0, count: 512)
    var r = l
    mixer.render(&l, &r, frames: 512)
    let before = mixer.snapshot
    precondition(before[1].playing && before[0].loaded)
    for reason in [DropBlock.busy, .playing, .stale, .unlinked] {
      do {
        _ = try DropBlock.validate(
          reason == .unlinked ? unlinked : a, current: reason == .stale ? b.file : a.file,
          busy: reason == .busy, playing: reason == .playing)
        fatalError()
      } catch let error as DropBlock { precondition(error == reason) }
    }
    drag.begin(aID, replacement, at: first)
    precondition(drag.release(aID, at: CGPoint(x: 21, y: 81)) == nil)
    drag.begin(aID, replacement, at: first)
    drag.cancel(aID)
    precondition(drag.release(aID, at: first) == nil)
    drag.begin(bID, replacement, at: first)
    do {
      try mount(drag.release(bID, at: second)!)
      fatalError()
    } catch DropBlock.playing {}
    drag.begin(aID, replacement, at: second)
    try mount(drag.release(aID, at: first)!)
    mixer.render(&l, &r, frames: 512)
    precondition(mixer.snapshot[0].loaded && !mixer.snapshot[0].playing)
    precondition(
      mixer.snapshot[1].playing
        && abs(mixer.snapshot[1].time - before[1].time - 512 / 44100.0) < 0.00001)
    print(
      "PASS: independent contacts, radial highlight, final hit, linked and local drops, busy/stale/unlinked rejection, cancel and live B continuity"
    )
  }
  @MainActor static func main() async throws {
    let waiting = try QRApproval.session(code: 802, body: nil, header: "")
    let approved = try QRApproval.session(code: 803, body: "", header: "MUSIC_U=synthetic")
    precondition(waiting == nil && approved != nil)
    do {
      _ = try QRApproval.session(code: 800, body: nil, header: "")
      fatalError()
    } catch LibraryError.expired {}
    do {
      _ = try QRApproval.session(code: 803, body: nil, header: "")
      fatalError()
    } catch LibraryError.login {}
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
    try checkDrop(dir)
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
