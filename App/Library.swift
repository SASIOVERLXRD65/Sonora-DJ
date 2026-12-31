import CoreImage.CIFilterBuiltins
// Sonora DJ, derived from MeloXWatch QR login and Sonora favorites. GPLv3, 2026-12-31.
import SwiftUI

@MainActor final class CloudLibrary: ObservableObject, FavoritesSource {
  private struct Key: Decodable {
    struct Payload: Decodable { let unikey: String? }
    let unikey: String?
    let data: Payload?
  }
  private struct Login: Decodable {
    let code: Int
    let cookie: String?
  }
  private struct Profile: Decodable {
    struct User: Decodable { let userId: Int }
    let profile: User?
  }
  private struct IDs: Decodable {
    let code: Int
    let ids: [Int]?
  }
  private struct Details: Decodable {
    let code: Int
    let songs: [Favorite]?
  }
  private lazy var api = WatchNeteaseClient(cookieProvider: { [weak self] in self?.cookie ?? "" })
  private var cookie = ""
  private var linkedAccount: Int?
  let pages = FavoritePages()
  @Published var qr: UIImage?
  @Published var message = ""
  @Published var busy = false
  @Published var files = [Int: URL]()
  @Published var local = [URL]()
  func addLocal(_ url: URL) {
    guard url.isFileURL else { return }
    local.removeAll { $0 == url }
    local.insert(url, at: 0)
  }
  func currentFile(_ item: CrateItem) -> URL? {
    if let song = item.songID { return files[song] }
    return local.first { $0.absoluteString == item.id }
  }
  private var job: Task<Void, Never>?
  private var generation = UUID()
  var signedIn: Bool { !cookie.isEmpty }

  func account() async throws -> Int {
    let result: Profile = try await api.eapi("/api/nuser/account/get", authenticated: true)
    guard let id = result.profile?.userId else { throw LibraryError.login }
    try Task.checkCancellation()
    if linkedAccount != id { files = [:] }
    linkedAccount = id
    return id
  }
  func likes(_ uid: Int) async throws -> [Int] {
    let result: IDs = try await api.eapi(
      "/api/song/like/get", data: ["uid": uid], authenticated: true)
    guard result.code == 200, let ids = result.ids else { throw LibraryError.page }
    return ids
  }
  func details(_ ids: [Int]) async throws -> [Favorite] {
    let json = try JSONEncoder().encode(ids.map { ["id": $0] })
    let result: Details = try await api.eapi(
      "/api/v3/song/detail",
      data: ["c": String(decoding: json, as: UTF8.self)], authenticated: true)
    guard result.code == 200, let songs = result.songs else { throw LibraryError.page }
    return songs
  }

  private func login() async throws {
    let result: Key = try await api.eapi("/api/login/qrcode/unikey", data: ["type": 3])
    try Task.checkCancellation()
    guard let key = result.unikey ?? result.data?.unikey, !key.isEmpty else {
      throw LibraryError.login
    }
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data("https://music.163.com/login?codekey=\(key)".utf8)
    guard let image = filter.outputImage,
      let bitmap = CIContext().createCGImage(image, from: image.extent)
    else { throw LibraryError.login }
    qr = UIImage(cgImage: bitmap)
    message = "请用网易云音乐扫码并确认"
    for _ in 0..<60 {
      try await Task.sleep(for: .seconds(2))
      let check: WatchNeteaseResponse<Login> = try await api.eapiResponse(
        "/api/login/qrcode/client/login", data: ["key": key, "type": 3])
      try Task.checkCancellation()
      let header = check.cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
      if let value = try QRApproval.session(code: check.value.code, body: check.value.cookie, header: header) {
        cookie = value
        qr = nil
        return
      }
    }
    throw LibraryError.expired
  }

  func logout() {
    generation = UUID()
    job?.cancel()
    pages.reset()
    cookie = ""
    linkedAccount = nil
    files = [:]
    qr = nil
    message = ""
    busy = false
  }
  func fetch(next: Bool = false) {
    guard !busy else { return }
    busy = true
    message = "正在连接网易云音乐"
    let token = generation
    job = Task {
      defer {
        if generation == token {
          busy = false
          qr = nil
        }
      }
      do {
        if !signedIn { try await login() }
        try Task.checkCancellation()
        message = "正在读取收藏"
        if next { try await pages.next(self) } else { try await pages.start(self) }
        try Task.checkCancellation()
        message = "已读取 \(pages.offset) / \(pages.ids.count) 首"
      } catch {
        guard token == generation else { return }
        message = error.localizedDescription
      }
    }
  }
}
