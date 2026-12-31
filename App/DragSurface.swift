// Sonora DJ, GPLv3. Local-only drag interaction, 2026-12-31.
import SwiftUI
import UIKit

@MainActor final class DragSurface: ObservableObject {
  weak var host: UIView?
  @Published var state = DeckDrop()
  @Published var notice = "长按曲目，拖至唱盘 A 或 B"
  func announce(_ text: String) {
    notice = text
    UIAccessibility.post(notification: .announcement, argument: text)
  }
  func drop(_ id: UUID, point: CGPoint, mount: (CrateItem, Int) -> Bool) {
    guard state.contacts[id] != nil else { return }
    var next = state
    guard let (item, side) = next.release(id, at: point) else {
      state.cancel(id)
      announce(DropBlock.outside.localizedDescription)
      return
    }
    guard mount(item, side) else {
      state.cancel(id)
      return
    }
    let animation: Animation =
      UIAccessibility.isReduceMotionEnabled
      ? .easeOut(duration: 0.12) : .spring(response: 0.33, dampingFraction: 0.77)
    withAnimation(animation, completionCriteria: .logicallyComplete) {
      state = next
    } completion: { [weak self] in
      self?.state.cancel(id)
    }
  }
}

struct DragOrigin: UIViewRepresentable {
  let surface: DragSurface
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    surface.host = view
    return view
  }
  func updateUIView(_ view: UIView, context: Context) { surface.host = view }
}

// The gesture recognizer tracks the originating finger across both scroll
// regions. Nothing is exported to the pasteboard, a file provider or another app.
struct RowContact: UIViewRepresentable {
  let item: CrateItem
  let surface: DragSurface
  let mount: (CrateItem, Int) -> Bool
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    let recognizer = UILongPressGestureRecognizer(
      target: context.coordinator, action: #selector(Handler.handle(_:)))
    recognizer.minimumPressDuration = 0.30
    recognizer.allowableMovement = 12
    recognizer.numberOfTouchesRequired = 1
    view.addGestureRecognizer(recognizer)
    return view
  }
  func makeCoordinator() -> Handler { Handler(self) }
  func updateUIView(_ view: UIView, context: Context) { context.coordinator.row = self }
  static func dismantleUIView(_ view: UIView, coordinator: Handler) { coordinator.abort() }

  @MainActor final class Handler: NSObject {
    var row: RowContact
    var id: UUID?
    init(_ row: RowContact) { self.row = row }
    func abort() {
      guard let id else { return }
      self.id = nil
      let surface = row.surface
      Task { @MainActor in surface.state.cancel(id) }
    }
    @objc func handle(_ gesture: UILongPressGestureRecognizer) {
      let surface = row.surface
      guard let host = surface.host, host.window != nil, host.window === gesture.view?.window else {
        abort()
        return
      }
      let point = gesture.location(in: host)
      switch gesture.state {
      case .began:
        let token = UUID()
        id = token
        surface.state.begin(token, row.item, at: point)
        surface.notice = row.item.file == nil ? "未准备 · 请先匹配本地文件" : "松开装盘 · 移出唱盘取消"
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
      case .changed:
        if let id { surface.state.move(id, to: point) }
      case .ended:
        if let id {
          self.id = nil
          surface.drop(id, point: point, mount: row.mount)
        }
      case .failed, .cancelled:
        abort()
      default: break
      }
    }
  }
}

struct FlyingCovers: View {
  @ObservedObject var surface: DragSurface
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(Array(surface.state.contacts.values)) { finger in
        let landed = finger.landed
        VStack(spacing: 4) {
          LocalCover(file: finger.item.file, name: finger.item.name)
            .frame(width: 66, height: 66).clipShape(.rect(cornerRadius: 12))
          Text(finger.item.name).font(.caption2.bold()).lineLimit(1).frame(width: 86)
        }
        .padding(6).background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.35)))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
        .scaleEffect(landed && !reduce ? 0.62 : 1)
        .opacity(landed ? 0 : 1)
        .position(x: finger.point.x, y: finger.point.y - (landed ? 0 : 34))
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct PlatterFrames: PreferenceKey {
  static var defaultValue: [Int: CGRect] { [:] }
  static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}
