import AVFoundation
import ImageIO
// Sonora DJ, GPLv3. Local artwork only, 2026-12-31.
import SwiftUI

private actor CoverReader {
  static let shared = CoverReader()
  private let cache: NSCache<NSURL, NSData> = {
    let result = NSCache<NSURL, NSData>()
    result.countLimit = 48
    result.totalCostLimit = 8 * 1024 * 1024
    return result
  }()

  func thumbnail(_ file: URL) async -> Data? {
    guard file.isFileURL, !Task.isCancelled else { return nil }
    if let data = cache.object(forKey: file as NSURL) { return data as Data }
    let access = file.startAccessingSecurityScopedResource()
    defer { if access { file.stopAccessingSecurityScopedResource() } }
    guard let metadata = try? await AVURLAsset(url: file).load(.commonMetadata),
      let item = AVMetadataItem.metadataItems(
        from: metadata, filteredByIdentifier: .commonIdentifierArtwork
      ).first,
      let data = try? await item.load(.dataValue), data.count <= 12 * 1024 * 1024,
      !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 320, kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let thumb = UIImage(cgImage: cg).jpegData(compressionQuality: 0.86)
    else { return nil }
    cache.setObject(thumb as NSData, forKey: file as NSURL, cost: thumb.count)
    return thumb
  }
}

struct LocalCover: View {
  let file: URL?
  let name: String
  @State private var artwork: UIImage?
  var body: some View {
    ZStack {
      if let artwork {
        Image(uiImage: artwork).resizable().scaledToFill()
      } else {
        let hue = Double(name.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }) / 360
        LinearGradient(
          colors: [Color(hue: hue, saturation: 0.45, brightness: 0.62), Color(white: 0.08)],
          startPoint: .topLeading, endPoint: .bottomTrailing)
        Image(systemName: "waveform").font(.title3.bold()).foregroundStyle(.white.opacity(0.82))
      }
    }
    .clipped().accessibilityHidden(true)
    .task(id: file) {
      artwork = nil
      if let file, let data = await CoverReader.shared.thumbnail(file), !Task.isCancelled {
        artwork = UIImage(data: data)
      }
    }
  }
}

struct VinylFace: View {
  let track: WorkspaceModel.Track?
  let tint: Color
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    GeometryReader { geo in
      let size = min(geo.size.width, geo.size.height)
      ZStack {
        Circle().fill(.black)
        AngularGradient(
          colors: [.black, Color(white: 0.16), .black, Color(white: 0.13), .black], center: .center)
        ForEach(1...18, id: \.self) { n in
          Circle().stroke(.white.opacity(0.085), lineWidth: 0.6).padding(CGFloat(n) * size / 65)
        }
        if let track {
          LocalCover(file: track.file, name: track.name)
            .frame(width: size * 0.44, height: size * 0.44).clipShape(Circle())
            .id(track.id)
            .transition(
              reduce
                ? .opacity
                : .asymmetric(
                  insertion: .move(edge: .top).combined(with: .opacity),
                  removal: .move(edge: .trailing).combined(with: .opacity)))
        } else {
          Circle().fill(tint.opacity(0.14)).frame(width: size * 0.44, height: size * 0.44)
          Image(systemName: "plus").foregroundStyle(tint)
        }
        Circle().stroke(tint.opacity(0.6), lineWidth: 1.5)
      }
      .frame(width: size, height: size).clipShape(Circle())
      .animation(
        reduce ? .easeOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.84),
        value: track?.id
      )
      .position(x: geo.size.width / 2, y: geo.size.height / 2)
    }.aspectRatio(1, contentMode: .fit)
  }
}
