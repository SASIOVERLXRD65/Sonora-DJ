// Derived from Sonora LibraryStore ordering and session checks. GPLv3. 2026-12-31.
import Foundation

struct Favorite: Identifiable, Decodable, Equatable {
  struct Artist: Decodable, Equatable { let name: String }
  let id: Int
  let name: String
  let ar: [Artist]?
}

@MainActor protocol FavoritesSource {
  func account() async throws -> Int
  func likes(_ uid: Int) async throws -> [Int]
  func details(_ ids: [Int]) async throws -> [Favorite]
}

enum LibraryError: LocalizedError {
  case login, page, expired
  var errorDescription: String? {
    switch self {
    case .login: return "登录无效，请重新扫码。"
    case .page: return "收藏读取失败，请重试。"
    case .expired: return "二维码已过期，请重新扫码。"
    }
  }
}

@MainActor final class FavoritePages {
  private(set) var uid: Int?
  private(set) var ids = [Int]()
  private(set) var offset = 0
  private(set) var rows = [Favorite]()
  private var generation = UUID()
  var more: Bool { offset < ids.count }

  func reset() {
    generation = UUID()
    uid = nil
    ids = []
    offset = 0
    rows = []
  }
  func start(_ source: FavoritesSource) async throws {
    reset()
    let token = generation
    let account = try await source.account()
    guard account > 0 else { throw LibraryError.login }
    guard generation == token else { throw CancellationError() }
    let list = try await source.likes(account)
    try Task.checkCancellation()
    guard generation == token else { throw CancellationError() }
    var seen = Set<Int>()
    uid = account
    ids = list.filter { $0 > 0 && seen.insert($0).inserted }
    try await next(source)
  }
  func next(_ source: FavoritesSource) async throws {
    guard more else { return }
    let token = generation
    let start = offset
    let page = Array(ids.dropFirst(start).prefix(100))
    let songs = try await source.details(page)
    try Task.checkCancellation()
    guard generation == token, offset == start else { throw CancellationError() }
    let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    guard page.contains(where: { byID[$0] != nil }) else { throw LibraryError.page }
    rows += page.map { byID[$0] ?? Favorite(id: $0, name: "详情不可用 · \($0)", ar: nil) }
    offset += page.count
  }
}

enum QRApproval {
  static func session(code: Int, body: String?, header: String) throws -> String? {
    switch code {
    case 801, 802: return nil
    case 800: throw LibraryError.expired
    case 803:
      for candidate in [body ?? "", header] {
        let fields = candidate.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        if fields.contains(where: { $0.hasPrefix("MUSIC_U=") && $0.count > 8 }) {
          return candidate
        }
      }
      fallthrough
    default: throw LibraryError.login
    }
  }
}
