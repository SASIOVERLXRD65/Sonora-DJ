// Sonora DJ, GPLv3. Manual collection and dual-deck drop surface, 2026-12-31.
import SwiftUI

struct CrateDesk: View {
  let model: WorkspaceModel
  let library: CloudLibrary
  let close: () -> Void
  @StateObject private var surface = DragSurface()
  @Environment(\.scenePhase) private var phase

  var body: some View {
    GeometryReader { geo in
      let split = geo.size.width >= 750 || geo.size.width > geo.size.height
      let small = geo.size.height < 490
      VStack(spacing: 6) {
        HStack {
          Button(action: close) {
            Label("混音台", systemImage: "chevron.backward")
          }.accessibilityIdentifier("close-crate")
          Spacer()
          Text("SONORA").font(.caption.bold()).tracking(3).foregroundStyle(.secondary)
        }.frame(height: 40)
        if split {
          HStack(spacing: 12) {
            console(short: small)
            browser.frame(width: min(400, max(220, geo.size.width * 0.37)))
          }
        } else {
          console(short: false).frame(height: min(392, geo.size.height * 0.44))
          browser
        }
      }
      .frame(width: geo.size.width, height: geo.size.height)
      .background(DragOrigin(surface: surface))
      .coordinateSpace(name: "crate")
      .overlay { FlyingCovers(surface: surface) }
      .onPreferenceChange(PlatterFrames.self) { rects in
        if surface.state.frames != rects {
          surface.state.cancelAll()
          surface.state.frames = rects
        }
      }
      .onChange(of: phase) { _, new in
        if new != .active { surface.state.cancelAll() }
      }
      .onDisappear { surface.state.cancelAll() }
    }
    .padding(.horizontal, 12)
    .background(Color(white: 0.045))
  }

  private var browser: some View {
    CrateBrowser(library: library, surface: surface, mount: mount)
      .background(Color(white: 0.095), in: .rect(cornerRadius: 18))
  }

  private func console(short: Bool) -> some View {
    VStack(spacing: short ? 2 : 8) {
      HStack(spacing: 12) {
        ForEach(0..<2, id: \.self) { side in
          ReceivingDeck(model: model, surface: surface, side: side, short: short)
        }
      }
      CrateFader(model: model)
      DropNotice(surface: surface)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func mount(_ item: CrateItem, _ side: Int) -> Bool {
    do {
      let file = try DropBlock.validate(
        item, current: library.currentFile(item),
        busy: model.loading[side], playing: model.unavailable(side))
      model.load(file, side: side, title: item.name)
      surface.announce(side == 0 ? "A 轨正在准备" : "B 轨正在准备")
      return true
    } catch {
      surface.announce(error.localizedDescription)
      return false
    }
  }
}

private struct DropNotice: View {
  @ObservedObject var surface: DragSurface
  var body: some View {
    Text(surface.notice).font(.caption).foregroundStyle(.secondary)
      .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: .infinity).frame(height: 34)
      .accessibilityIdentifier("drop-notice")
  }
}

private struct CrateFader: View {
  @ObservedObject var model: WorkspaceModel
  var body: some View {
    HStack {
      Text("A").foregroundStyle(.red)
      Slider(value: Binding(get: { model.cross }, set: model.setCross), in: 0...1)
        .tint(.white).accessibilityLabel("交叉推子")
      Text("B").foregroundStyle(.cyan)
    }.font(.caption.bold()).frame(maxWidth: 420)
  }
}

private struct ReceivingDeck: View {
  @ObservedObject var model: WorkspaceModel
  @ObservedObject var surface: DragSurface
  let side: Int
  let short: Bool
  var body: some View {
    let label = side == 0 ? "A" : "B"
    let tint: Color = side == 0 ? .red : .cyan
    let current = model.tracks[side]
    let pos = model.snapshot?[side]
    let playing = pos?.playing == true
    let busy = model.loading[side]
    let strength = surface.state.proximity(side)
    let needsFile = surface.state.contacts.values.contains {
      !$0.landed && $0.item.file == nil && surface.state.target($0.point) == side
    }
    let blocked = busy || playing || pos?.scratching == true || needsFile
    let inside = surface.state.contacts.values.contains {
      !$0.landed && surface.state.target($0.point) == side
    }
    VStack(spacing: short ? 2 : 9) {
      HStack(spacing: 5) {
        Text(label).bold().foregroundStyle(tint)
        Text(current?.name ?? "空轨").lineLimit(1)
          .accessibilityIdentifier("deck-name-\(side)")
      }.font(.subheadline)
      GeometryReader { geo in
        let size = max(1, min(geo.size.width - 8, geo.size.height - 8, 360))
        VinylFace(track: current, tint: tint)
          .frame(width: size, height: size)
          .overlay {
            Circle().stroke(blocked ? Color.orange : tint, lineWidth: 1 + 5 * strength)
              .opacity(Double(strength)).shadow(
                color: tint.opacity(Double(strength) * 0.65), radius: 10)
            if inside {
              Text(needsFile ? "未匹配文件" : (blocked ? "暂不可装入" : "松开装入 " + label))
                .font(.caption.bold()).padding(6).background(.ultraThinMaterial, in: .capsule)
            }
          }
          .background {
            GeometryReader { vinyl in
              Color.clear.preference(
                key: PlatterFrames.self,
                value: [side: vinyl.frame(in: .named("crate"))])
            }
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(label + " 轨唱盘")
          .accessibilityValue(current?.name ?? "空轨")
          .accessibilityIdentifier("drop-deck-\(side)")
          .position(x: geo.size.width / 2, y: geo.size.height / 2)
      }
      HStack(spacing: 6) {
        if busy {
          Button("取消准备") {
            model.cancelLoad(side)
            surface.announce(label + " 轨已取消")
          }.accessibilityIdentifier("cancel-\(side)")
        } else {
          Button {
            model.toggle(side)
          } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 36, height: 32)
          }.disabled(current == nil)
            .accessibilityLabel((playing ? "暂停 " : "播放 ") + label)
            .accessibilityIdentifier("transport-\(side)")
          Text(String(format: "%.1f s", pos?.time ?? 0)).font(.caption.monospacedDigit())
            .lineLimit(1).accessibilityIdentifier("clock-\(side)")
        }
      }.buttonStyle(.bordered).tint(tint).frame(height: 44)
    }.frame(maxWidth: .infinity)
      .onChange(of: current?.id) { _, id in
        if id != nil { surface.announce(label + " 轨已装入 " + (current?.name ?? "")) }
      }
      .onChange(of: model.error) { _, value in
        if value != nil && surface.notice.hasPrefix(label) { surface.announce(label + " 轨装入失败") }
      }
  }
}

private struct CrateBrowser: View {
  @ObservedObject var library: CloudLibrary
  let surface: DragSurface
  let mount: (CrateItem, Int) -> Bool
  @State private var local = false
  @State private var query = ""
  @State private var picker = false
  @State private var match: Int?
  @State private var display = [CrateItem]()

  private func refresh() {
    let items =
      local
      ? library.local.map { CrateItem(local: $0) }
      : library.pages.rows.map { CrateItem($0, file: library.files[$0.id]) }
    display = items.filter {
      query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        || $0.detail.localizedCaseInsensitiveContains(query)
    }
  }

  var body: some View {
    VStack(spacing: 6) {
      Picker("来源", selection: $local) {
        Text("我的喜欢").tag(false)
        Text("本地文件").tag(true)
      }.pickerStyle(.segmented)
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索已载入曲目", text: $query).font(.subheadline)
        if local {
          Button {
            match = nil
            picker = true
          } label: {
            Image(systemName: "plus.circle.fill").frame(width: 38, height: 36)
          }.accessibilityLabel("添加本地文件")
        } else {
          Menu {
            if !library.busy {
              Button(library.signedIn ? "刷新收藏" : "扫码登录") { library.fetch() }
            }
            if library.signedIn || library.busy {
              Button("取消并退出账号", role: .destructive) { library.logout() }
            }
          } label: {
            Image(systemName: "person.crop.circle").frame(width: 38, height: 36)
          }.accessibilityLabel("网易云账号")
        }
      }
      ScrollView {
        LazyVStack(spacing: 6) {
          if !local { account }
          if display.isEmpty && local { Text("点 + 添加有权使用的音频").font(.caption) }
          ForEach(display) { item in
            CrateRow(item: item, surface: surface, mount: mount) {
              match = item.songID
              picker = true
            }
          }
          if !local && library.pages.more {
            Button("加载下一页 / 重试") { library.fetch(next: true) }.disabled(library.busy)
          }
        }
      }.scrollDismissesKeyboard(.immediately)
    }
    .padding(10)
    .onAppear { refresh() }
    .onChange(of: library.busy) { _, _ in refresh() }
    .onChange(of: library.files) { _, _ in refresh() }
    .onChange(of: library.local) { _, _ in refresh() }
    .onChange(of: library.signedIn) { _, _ in refresh() }
    .onChange(of: local) { _, _ in
      surface.state.cancelAll()
      query = ""
      refresh()
    }
    .onChange(of: query) { _, _ in refresh() }
    .sheet(isPresented: $picker) {
      AudioPicker { url in
        picker = false
        guard let url else { return }
        if let match {
          if library.pages.uid != nil { library.files[match] = url }
        } else {
          library.addLocal(url)
        }
      }
    }
    .onDisappear { if !library.signedIn && library.busy { library.logout() } }
  }

  @ViewBuilder private var account: some View {
    if let qr = library.qr {
      Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
        .frame(maxWidth: 190).padding().background(.white)
    }
    if !library.message.isEmpty {
      Text(library.message).font(.caption).foregroundStyle(.secondary)
    }
    if !library.busy && display.isEmpty {
      Button(library.signedIn ? "刷新收藏 / 重试" : "网易云扫码登录") { library.fetch() }
        .buttonStyle(.bordered)
      Text("仅同步元数据。请关联合法本地文件，匹配仅本次会话有效。")
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}

private struct CrateRow: View {
  let item: CrateItem
  let surface: DragSurface
  let mount: (CrateItem, Int) -> Bool
  let link: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      HStack(spacing: 9) {
        LocalCover(file: item.file, name: item.name).frame(width: 46, height: 46).clipShape(
          .rect(cornerRadius: 8))
        VStack(alignment: .leading, spacing: 3) {
          Text(item.name).font(.subheadline.weight(.medium))
          Text(item.file == nil ? "未准备 · 匹配文件" : (item.detail.isEmpty ? "本地音频" : item.detail))
            .foregroundStyle(item.file == nil ? Color.orange : .secondary).font(.caption)
        }.lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { RowContact(item: item, surface: surface, mount: mount).accessibilityHidden(true) }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(item.name + (item.file == nil ? "，未匹配音频" : ""))
      .accessibilityIdentifier("crate-row-\(item.songID ?? 0)")
      .accessibilityAction(named: "装入 A") { _ = mount(item, 0) }
      .accessibilityAction(named: "装入 B") { _ = mount(item, 1) }
      Menu {
        if item.songID != nil { Button(item.file == nil ? "匹配文件" : "重新匹配", action: link) }
        Button("装入 A") { _ = mount(item, 0) }
        Button("装入 B") { _ = mount(item, 1) }
      } label: {
        Image(systemName: item.file == nil ? "link" : "ellipsis.circle")
          .frame(width: 40, height: 44)
      }.accessibilityLabel(item.name + " 装盘选项")
        .accessibilityIdentifier("crate-options-\(item.songID ?? 0)")
    }.padding(.vertical, 4)
  }
}
