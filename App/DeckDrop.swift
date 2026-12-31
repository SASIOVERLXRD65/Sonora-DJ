// Sonora DJ, GPLv3. Native manual deck loading, 2026-12-31.
import Foundation
#if canImport(CoreGraphics)
  import CoreGraphics
#endif

struct CrateItem: Identifiable, Equatable {
  let id: String
  let name: String
  let detail: String
  let file: URL?
  var songID: Int? { Int(id) }
  init(_ song: Favorite, file: URL?) {
    id = String(song.id)
    name = song.name
    detail = song.ar?.map(\.name).joined(separator: " / ") ?? ""
    self.file = file
  }
  init(local url: URL) {
    id = url.absoluteString
    name = url.deletingPathExtension().lastPathComponent
    detail = url.pathExtension.uppercased()
    file = url
  }
}

enum DropBlock: LocalizedError, Equatable {
  case unlinked, busy, playing, stale, outside
  var errorDescription: String? {
    switch self {
    case .unlinked: return "未匹配音频，请先关联有权使用的本地文件。"
    case .busy: return "目标唱盘正在准备，请等待或取消。"
    case .playing: return "请先暂停目标唱盘，另一轨可继续播放。"
    case .stale: return "文件关联已改变，请重新选择。"
    case .outside: return "已取消，未落在唱盘内。"
    }
  }

  static func validate(_ item: CrateItem, current: URL?, busy: Bool, playing: Bool) throws -> URL {
    guard let url = item.file, url.isFileURL else { throw DropBlock.unlinked }
    guard url == current else { throw DropBlock.stale }
    guard !busy else { throw DropBlock.busy }
    guard !playing else { throw DropBlock.playing }
    return url
  }
}

// Each recognizer owns exactly one contact. A release is resolved against the
// final touch coordinate, never the previous hover or the card's drawn bounds.
struct DeckDrop {
  struct Contact: Identifiable {
    let id: UUID
    let item: CrateItem
    var point: CGPoint
    var landed = false
  }
  var frames: [Int: CGRect] = [:]
  private(set) var contacts: [UUID: Contact] = [:]

  func distance(_ point: CGPoint, side: Int) -> CGFloat {
    guard let frame = frames[side], !frame.isEmpty else { return .infinity }
    return hypot(point.x - frame.midX, point.y - frame.midY) / (min(frame.width, frame.height) / 2)
  }
  func target(_ point: CGPoint) -> Int? {
    let a = distance(point, side: 0)
    let b = distance(point, side: 1)
    guard min(a, b) <= 1 && a != b else { return nil }
    return a < b ? 0 : 1
  }
  func proximity(_ side: Int) -> CGFloat {
    contacts.values.filter { !$0.landed }.map {
      min(1, max(0, 1.5 - distance($0.point, side: side)))
    }.max() ?? 0
  }
  mutating func begin(_ id: UUID, _ item: CrateItem, at point: CGPoint) {
    contacts[id] = Contact(id: id, item: item, point: point)
  }
  mutating func move(_ id: UUID, to point: CGPoint) {
    guard contacts[id]?.landed == false else { return }
    contacts[id]?.point = point
  }
  mutating func release(_ id: UUID, at point: CGPoint) -> (CrateItem, Int)? {
    guard let touch = contacts[id], !touch.landed else { return nil }
    guard let side = target(point), let rect = frames[side] else {
      cancel(id)
      return nil
    }
    contacts[id]?.point = CGPoint(x: rect.midX, y: rect.midY)
    contacts[id]?.landed = true
    return (touch.item, side)
  }
  mutating func cancel(_ id: UUID) { contacts[id] = nil }
  mutating func cancelAll() { contacts.removeAll() }
}
