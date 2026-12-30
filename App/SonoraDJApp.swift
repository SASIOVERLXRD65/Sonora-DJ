import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import AudioStreaming

@main
struct SonoraDJApp: App {
    var body: some Scene {
        WindowGroup { Workspace() }
    }
}

@MainActor final class WorkspaceModel: ObservableObject {
    struct Track: Sendable {
        var name: String
        var duration: Double
        var tempo: DJGrid?
    }
    private struct Prepared: @unchecked Sendable {
        let buffer: DJBuffer
        let track: Track
    }
    @Published private(set) var tracks: [Track?] = [nil, nil]
    @Published private(set) var snapshot: DJSnapshot?
    @Published private(set) var loading: [Bool] = [false, false]
    @Published var error: String?
    @Published var cross: Float = 0
    private var mixer: DJMixer?
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?

    private func output() throws -> DJMixer {
        if let mixer { return mixer }
        guard let m = DJMixer(),
              let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)
        else { throw WorkspaceError.audio }
        let e = AVAudioEngine()
        let n = AVAudioSourceNode(format: format) { _, _, count, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count == 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self)
            else { return -50 }
            m.render(left, right, frames: Int32(count))
            return noErr
        }
        e.attach(n)
        e.connect(n, to: e.mainMixerNode, format: format)
        self.engine = e
        self.source = n
        self.mixer = m
        _ = m.set(.cross(cross))
        return m
    }
    func tick() { if let mixer { snapshot = mixer.snapshot } }
    func load(_ url: URL, side: Int) async {
        guard (0...1).contains(side), !loading[side] else { return }
        if snapshot?[side].playing == true {
            error = "请先暂停目标唱盘，另一张唱盘可继续播放。"
            return
        }
        loading[side] = true
        defer { loading[side] = false }
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let b = try DJWaveFile.read(url, check: { try Task.checkCancellation() }, consume: { _,_,_ in })
                else { throw WorkspaceError.format }
                let wave = b.waveform()
                let grid = DJGrid.measure(wave, tail: false, model: nil, samples: b.beatWindow(tail: false))
                return Prepared(buffer: b, track: Track(name: url.deletingPathExtension().lastPathComponent, duration: b.duration, tempo: grid))
            }.value
            try Task.checkCancellation()
            let m = try output()
            guard !m.snapshot[side].playing, m.mount(side, result.buffer) else { throw WorkspaceError.busy }
            tracks[side] = result.track
            tick()
        } catch { self.error = error.localizedDescription }
    }
    func toggle(_ side: Int) {
        guard tracks[side] != nil else { return }
        do {
            let m = try output()
            if engine?.isRunning != true {
                try AVAudioSession.sharedInstance().setCategory(.playback)
                try AVAudioSession.sharedInstance().setActive(true)
                engine?.prepare()
                try engine?.start()
            }
            guard m.set(.play(!m.snapshot[side].playing), on: side) else { throw WorkspaceError.busy }
            tick()
        } catch { self.error = error.localizedDescription }
    }
    func seek(_ side: Int, time: Double) {
        guard let mixer, mixer.set(.seek(time), on: side) else { return }
        tick()
    }
    func setCross(_ x: Float) {
        if let mixer { if mixer.set(.cross(x)) { cross = x } }
        else { cross = x }
    }
    enum WorkspaceError: LocalizedError {
        case audio, format, busy
        var errorDescription: String? {
            switch self {
            case .audio: return "无法启动音频引擎。"
            case .format: return "当前开发版本仅支持本地 44.1 kHz、16 位立体声 WAV。"
            case .busy: return "目标唱盘正在播放或控制队列繁忙，请重试。"
            }
        }
    }
}

struct Workspace: View {
    @StateObject private var model = WorkspaceModel()
    @State private var importer = false
    @State private var target = 0
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    HStack {
                        Text("SONORA DJ").font(.title2.bold()).tracking(2)
                        Spacer()
                        Text("开发预览 · 手动").foregroundStyle(.secondary)
                    }
                    if geometry.size.width > 700 {
                        HStack(spacing: 24) { deck(0); deck(1) }
                    } else {
                        VStack(spacing: 24) { deck(0); deck(1) }
                    }
                    HStack {
                        Text("A").foregroundStyle(.red)
                        Slider(value: Binding(get: { model.cross }, set: { model.setCross($0) }), in: 0...1)
                            .tint(.white)
                        Text("B").foregroundStyle(.cyan)
                    }
                    Text("当前仅支持已授权本地 WAV 导入；在线曲库、专业手动控制与拖放正在迁移。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(24)
            }
        }
        .background(Color(white: 0.055)).preferredColorScheme(.dark)
        .fileImporter(isPresented: $importer, allowedContentTypes: [.wav]) { result in
            switch result {
            case .success(let url):
                let side = target
                Task { await model.load(url, side: side) }
            case .failure(let error): model.error = error.localizedDescription
            }
        }
        .alert("Sonora DJ", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .task {
            while !Task.isCancelled {
                model.tick()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }
    @ViewBuilder private func deck(_ side: Int) -> some View {
        let track = model.tracks[side]
        let position = model.snapshot?[side]
        let tint: Color = side == 0 ? .red : .cyan
        VStack(spacing: 14) {
            HStack {
                Text(side == 0 ? "DECK A" : "DECK B").font(.caption.monospaced().bold()).foregroundStyle(tint)
                Spacer()
                if let bpm = track?.tempo?.bpm {
                    Text(String(format: "%.1f BPM", bpm * (position?.rate ?? 1))).monospacedDigit()
                } else { Text("BPM —").foregroundStyle(.secondary) }
            }
            ZStack {
                Circle().fill(.black)
                ForEach(0..<18) { i in Circle().stroke(Color.white.opacity(0.075), lineWidth: 1).padding(CGFloat(i)*5) }
                Circle().fill(tint.opacity(0.22)).frame(width: 90, height: 90)
                Image(systemName: "waveform").font(.system(size: 30)).foregroundStyle(tint)
                Circle().stroke(tint.opacity(0.5), lineWidth: 2)
            }
            .frame(maxWidth: 240).aspectRatio(1, contentMode: .fit)
            Text(track?.name ?? "选择本地歌曲").font(.headline).lineLimit(1)
            Text(String(format: "%.1f / %.1f s", position?.time ?? 0, track?.duration ?? 0))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack {
                Button { target = side; importer = true } label: {
                    Label(model.loading[side] ? "分析中" : "装入", systemImage: "folder")
                }.disabled(model.loading[side])
                Button { model.toggle(side) } label: {
                    Image(systemName: (position?.playing ?? false) ? "pause.fill" : "play.fill")
                }.disabled(track == nil)
            }.buttonStyle(.borderedProminent).tint(tint)
        }.padding(20).frame(maxWidth: .infinity)
            .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 20))
    }
}
