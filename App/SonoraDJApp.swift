import Combine
import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import AudioToolbox
import AudioStreaming

@main
struct SonoraDJApp: App {
    var body: some Scene {
        WindowGroup { Workspace() }
    }
}

@MainActor final class WorkspaceModel: ObservableObject {
    struct Track: Sendable {
        let id: UUID
        let file: URL
        var name: String
        var duration: Double
        var tempo: DJGrid?
        var waveform: [Float]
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
    @Published private(set) var speeds = [1.0, 1.0]
    @Published private(set) var cues: [Double?] = [nil, nil]
    @Published private(set) var loopBeats = [0, 0]
    @Published private(set) var strips = [DJStrip(), DJStrip()]
    private var loadIDs = [UUID(), UUID()]
    private var loaders: [Task<Prepared, Error>?] = [nil, nil]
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
    func tick() {
        guard let state = mixer?.snapshot else { return }
        if snapshot != state { snapshot = state }
    }
    func unavailable(_ side: Int) -> Bool {
        guard let state = mixer?.snapshot[side] else { return false }
        return state.playing || state.scratching
    }
    func load(_ url: URL, side: Int, title: String? = nil) {
        guard (0...1).contains(side), !loading[side] else { return }
        if unavailable(side) {
            error = "请先暂停目标唱盘，另一张唱盘可继续播放。"
            return
        }
        loading[side] = true
        let id = UUID()
        loadIDs[side] = id
        let task = Task.detached(priority: .userInitiated) {
            try Self.prepare(url, id: id, title: title)
        }
        loaders[side] = task
        Task { await finish(task, id: id, side: side) }
    }
    private func finish(_ task: Task<Prepared, Error>, id: UUID, side: Int) async {
        defer { if loadIDs[side] == id { loading[side] = false; loaders[side] = nil } }
        do {
            let result = try await task.value
            guard loadIDs[side] == id else { return }
            try Task.checkCancellation()
            let m = try output()
            guard !unavailable(side), m.mount(side, result.buffer) else { throw WorkspaceError.busy }
            tracks[side] = result.track
            speeds[side] = 1; cues[side] = nil; loopBeats[side] = 0
            tick()
        } catch { if loadIDs[side] == id && !(error is CancellationError) { self.error = error.localizedDescription } }
    }
    nonisolated private static func prepare(_ url: URL, id: UUID, title: String?) throws -> Prepared {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let copy = try StagedAudio.copy(url)
        defer { try? FileManager.default.removeItem(at: copy) }
        let b = try Self.decode(copy)
        try Task.checkCancellation()
        let wave = b.waveform()
        try Task.checkCancellation()
        let grid = DJGrid.measure(wave, tail: false, model: nil, samples: b.beatWindow(tail: false))
        let display = stride(from: 0, to: wave.count, by: max(1, wave.count / 128)).prefix(160).map { wave[$0] }
        return Prepared(buffer: b, track: Track(id: id, file: url, name: title ?? url.deletingPathExtension().lastPathComponent, duration: b.duration, tempo: grid, waveform: display))
    }
    func cancelLoad(_ side: Int) {
        loadIDs[side] = UUID()
        loaders[side]?.cancel()
        loaders[side] = nil
        loading[side] = false
    }
    nonisolated private static func decode(_ url: URL) throws -> DJBuffer {
        try Task.checkCancellation()
        if let wav = try DJWaveFile.read(url, check: { try Task.checkCancellation() }, consume: { _,_,_ in }) {
            return wav
        }
        var file: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &file) == noErr, let file else { throw WorkspaceError.format }
        defer { ExtAudioFileDispose(file) }
        var format = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 16, mReserved: 0)
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &format) == noErr,
            let pcm = DJBuffer() else { throw WorkspaceError.format }
        var samples = [Int16](repeating: 0, count: 8192 * 2)
        while true {
            try Task.checkCancellation()
            var frames: UInt32 = 8192
            let status = samples.withUnsafeMutableBytes { bytes -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
                      mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                return ExtAudioFileRead(file, &frames, &list)
            }
            guard status == noErr, frames <= 8192 else { throw WorkspaceError.format }
            if frames == 0 { break }
            guard pcm.frames + Int(frames) <= 44100 * 600 else { throw WorkspaceError.format }
            guard samples.withUnsafeBufferPointer({ p in
                pcm.append(UnsafeBufferPointer(rebasing: p[..<(Int(frames) * 2)]))
            }) else { throw WorkspaceError.format }
        }
        guard pcm.frames >= 44100 * 3 else { throw WorkspaceError.format }
        return pcm
    }
    func speed(_ side: Int, _ rate: Double) {
        guard let mixer, mixer.set(.speed(rate), on: side) else { return }
        speeds[side] = rate
    }
    func cue(_ side: Int) {
        guard let mixer, let track = tracks[side] else { return }
        if let cue = cues[side] { _ = mixer.set(.seek(cue), on: side) }
        else { cues[side] = min(track.duration, mixer.snapshot[side].time) }
        tick()
    }
    func clearCue(_ side: Int) { cues[side] = nil }
    func loop(_ side: Int, _ beats: Int) {
        guard let mixer, let track = tracks[side] else { return }
        if loopBeats[side] == beats {
            if mixer.set(.loop(0, 0), on: side) { loopBeats[side] = 0 }
            return
        }
        guard let bpm = track.tempo?.bpm, bpm > 0 else { return }
        let start = mixer.snapshot[side].time
        let end = min(track.duration, start + 60 * Double(beats) / bpm)
        guard end > start, mixer.set(.loop(start,end), on: side) else { return }
        loopBeats[side] = beats
    }
    func syncTempo(_ side: Int) {
        guard let a = tracks[side]?.tempo?.bpm, let b = tracks[1-side]?.tempo?.bpm, a > 0 else { return }
        let rate = b * speeds[1-side] / a
        guard (0.84...1.16).contains(rate) else { error = "两首歌速度差太大，请手动调速。"; return }
        speed(side, rate)
    }
    func setStrip(_ side: Int, key: WritableKeyPath<DJStrip, Float>, value: Float) {
        var strip = strips[side]; strip[keyPath: key] = value
        if let mixer { guard mixer.set(.mix(strip), on: side) else { return } }
        strips[side] = strip
    }
    func scratch(_ side: Int, active: Bool, time: Double) {
        guard let mixer, !active || !loading[side] else { return }
        if mixer.set(.scratch(active, time), on: side) { loopBeats[side] = 0 }
    }
    func toggle(_ side: Int) {
        guard !loading[side], tracks[side] != nil else { return }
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
            case .format: return "无法解码该音频（支持系统可读的本地 MP3、M4A、WAV 等，时长 3 秒至 10 分钟；不支持受保护文件）。"
            case .busy: return "目标唱盘正在播放或控制队列繁忙，请重试。"
            }
        }
    }
}

struct Workspace: View {
    @StateObject private var model = WorkspaceModel()
    @StateObject private var library = CloudLibrary()
    @State private var showingError = false
    @State private var likes = false
    @State private var importer = false
    @State private var target = 0
    @State private var scratchStart: [Double?] = [nil, nil]
    var body: some View {
        GeometryReader { geometry in
            if likes {
                CrateDesk(model: model, library: library) { likes = false }
            } else {
                ScrollView {
                    VStack(spacing: 24) {
                        HStack {
                            Text("SONORA DJ").font(.title2.bold()).tracking(2)
                            Spacer()
                            Button {
                                for side in 0...1 where scratchStart[side] != nil {
                                    model.scratch(side, active: false, time: model.snapshot?[side].time ?? 0)
                                    scratchStart[side] = nil
                                }
                                likes = true
                            } label: {
                                Label("曲库", systemImage: "rectangle.stack.fill")
                            }.buttonStyle(.bordered).accessibilityIdentifier("open-crate")
                        }
                        if geometry.size.width > 550 {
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
                        Text("导入已授权本地音频，A/B 可同时播放。中间推子控制混音；SYNC 仅匹配速度，不保证节拍对齐。收藏只同步元数据。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding(24)
                }
            }
        }
        .background(Color(white: 0.055)).preferredColorScheme(.dark)
        .sheet(isPresented: $importer) {
            AudioPicker { url in
                importer = false
                guard let url else { return }
                let side = target
                library.addLocal(url)
                model.load(url, side: side)
            }
        }
        // Dismissal writes only view-local state. Repeated identical errors still present.
        .onReceive(model.$error.dropFirst()) { message in
            if message != nil { showingError = true }
        }
        .alert("Sonora DJ", isPresented: $showingError) {
            Button("好", role: .cancel) {}
        } message: { Text(model.error ?? "") }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            await library.provideTestCollection()
            #endif
            while !Task.isCancelled {
                model.tick()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }
    private func stripSlider(_ side: Int, _ name: String, _ key: WritableKeyPath<DJStrip,Float>, _ range: ClosedRange<Float>, _ tint: Color) -> some View {
        HStack {
            Text(name).font(.caption.monospaced()).frame(width: 48, alignment: .leading)
            Slider(value: Binding(get: { model.strips[side][keyPath: key] }, set: { model.setStrip(side,key:key,value:$0) }), in: range).tint(tint)
            Text(String(format:"%.1f",model.strips[side][keyPath:key])).font(.caption.monospacedDigit()).frame(width: 40)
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
                    Text(String(format: "%.1f BPM", bpm * model.speeds[side])).monospacedDigit()
                } else { Text("BPM —").foregroundStyle(.secondary) }
            }
            VinylFace(track: track, tint: tint)
            .frame(maxWidth: 210).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 5).onChanged { v in
                guard let track, !model.loading[side] else { return }
                if scratchStart[side] == nil { scratchStart[side] = position?.time ?? 0 }
                let t = max(0, min(track.duration, (scratchStart[side] ?? 0) + Double(v.translation.width) / 55))
                model.scratch(side, active: true, time: t)
            }.onEnded { _ in
                if scratchStart[side] != nil {
                    model.scratch(side, active: false, time: model.snapshot?[side].time ?? 0)
                    scratchStart[side] = nil
                }
            })
            Text(track?.name ?? "选择本地歌曲").font(.headline).lineLimit(1)
            Text(String(format: "%.1f / %.1f s", position?.time ?? 0, track?.duration ?? 0))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if let track {
                GeometryReader { g in
                    let maxValue = max(0.001, track.waveform.max() ?? 1)
                    HStack(alignment: .center, spacing: 1) {
                        ForEach(Array(track.waveform.enumerated()), id: \.offset) { index, v in
                            Rectangle().fill(Double(index) / Double(max(1,track.waveform.count)) < (position?.time ?? 0) / max(1,track.duration) ? tint : tint.opacity(0.35))
                                .frame(height: max(1, g.size.height * CGFloat(v / maxValue)))
                        }
                    }
                }.frame(height: 28)
                Slider(value: Binding(get: { min(track.duration,position?.time ?? 0) }, set: { model.seek(side,time:$0) }), in: 0...max(1,track.duration)).tint(tint)
                HStack {
                    Text("速度").font(.caption)
                    Slider(value: Binding(get: { model.speeds[side] }, set: { model.speed(side,$0) }), in: 0.84...1.16).tint(tint)
                    Text(String(format:"%+.1f%%",(model.speeds[side]-1)*100)).font(.caption.monospacedDigit())
                    Button("归零") { model.speed(side,1) }.font(.caption)
                }
            }
            HStack {
                Button { if model.loading[side] { model.cancelLoad(side) } else { target = side; importer = true } } label: {
                    Label(model.loading[side] ? "取消准备" : "装入", systemImage: "folder")
                }
                Button { model.toggle(side) } label: {
                    Image(systemName: (position?.playing ?? false) ? "pause.fill" : "play.fill")
                }.disabled(track == nil)
            }.buttonStyle(.borderedProminent).tint(tint)
            HStack {
                Button(model.cues[side] == nil ? "+ CUE" : "CUE") { model.cue(side) }
                    .contextMenu { Button("清除 CUE") { model.clearCue(side) } }
                Button("SYNC BPM") { model.syncTempo(side) }.disabled(track?.tempo == nil || model.tracks[1-side]?.tempo == nil)
            }.buttonStyle(.bordered).tint(tint).disabled(track == nil)
            HStack {
                Text("LOOP")
                ForEach([4,8,16],id: \.self) { beats in
                    Button(String(beats)) { model.loop(side,beats) }
                        .buttonStyle(.borderedProminent).tint(model.loopBeats[side] == beats ? tint : .gray)
                }
            }.font(.caption).disabled(track?.tempo == nil)
            VStack(spacing: 4) {
                stripSlider(side,"GAIN", \.gain, -12...12,tint)
                stripSlider(side,"HI", \.high, -12...12,tint)
                stripSlider(side,"MID", \.mid, -12...12,tint)
                stripSlider(side,"LOW", \.low, -12...12,tint)
                stripSlider(side,"FILTER", \.filter, -1...1,tint)
                stripSlider(side,"VOL", \.fader, 0...1,tint)
            }.disabled(track == nil)
        }.padding(20).frame(maxWidth: .infinity)
            .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 20))
    }
}
