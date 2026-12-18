import AVFoundation
import SwiftUI
import UIKit

@MainActor final class Playback: ObservableObject {
    let player = AVPlayer()
    @Published var preparing = true
    @Published var failure: String?
    @Published var position = 0.0
    @Published var length = 0.0
    @Published var playing = false
    @Published var ended = false
    @Published var captured = false
    @Published var subtitle = ""
    @Published var nextHint: Int?
    @Published var selectedSubtitle: SubtitleTrack?
    @Published var subtitleError: String?
    private var subtitleRequest = 0
    private var entries: [(Segment, AVURLAsset)] = []
    private var index = 0
    private var observer: Any?
    private var endToken: NSObjectProtocol?
    private var failToken: NSObjectProtocol?
    private var status: NSKeyValueObservation?
    private var screenToken: NSObjectProtocol?
    private var active = false
    private var generation = 0
    private var seeking = false
    private var lastSync = Date.distantPast
    private var latestSave: Task<Void, Never>?
    private var cues: [Cue] = []
    private let api: Backend
    private let title: Title
    private let catalog: Catalog
    private let bookmarkKey: String
    private let accountID: String
    init(api: Backend, title: Title, catalog: Catalog, accountID: String) {
        self.api = api; self.title = title; self.catalog = catalog; self.accountID = accountID
        self.bookmarkKey = "oaflix.resume.\(accountID).\(title.id)"
        self.selectedSubtitle = title.subtitle_tracks?.first
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true
    }
    func prepare() async {
        active = true; generation += 1
        let token = generation
        preparing = true; failure = nil; ended = false
        do {
            guard catalog.available(title), let feature = title.featurePath else { throw BackendError.media }
            var paths: [(Segment.Kind, String)] = []
            if let brand = catalog.intros.first(where: { $0.intro_kind == "brand" && $0.is_default == true }) { paths.append((.brand, brand.storage_path)) }
            if let creator = catalog.intros.first(where: { $0.id == title.intro_id && $0.intro_kind != "brand" }) { paths.append((.creator, creator.storage_path)) }
            paths.append((.feature, feature))
            var assets: [(Segment, AVURLAsset)] = []
            for (kind, path) in paths {
                let asset = AVURLAsset(url: try await api.media(path))
                let duration = (try await asset.load(.duration)).seconds
                guard duration.isFinite, duration > 0 else { throw BackendError.media }
                assets.append((Segment(kind: kind, duration: duration), asset))
            }
            guard active, token == generation else { return }
            entries = assets
            length = PlaybackTimeline.total(assets.map { $0.0 }) ?? 0
            let local = UserDefaults.standard.data(forKey: bookmarkKey).flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) }
            let remote = local == nil ? (try? await api.watchPosition(title.id)) : nil
            guard active, token == generation else { return }
            let cursor = local ?? remote.map { Cursor(kind: .feature, seconds: $0) } ?? Cursor(kind: assets[0].0.kind, seconds: 0)
            let startIndex = entries.firstIndex(where: { $0.0.kind == cursor.kind }) ?? 0
            installObservers()
            preparing = false
            load(index: startIndex, time: cursor.kind == entries[startIndex].0.kind ? cursor.seconds : 0, autoplay: true)
            await selectSubtitle(selectedSubtitle)
        } catch {
            guard active, generation == token else { return }
            preparing = false; failure = error.localizedDescription
        }
    }
    func selectSubtitle(_ track: SubtitleTrack?) async {
        subtitleRequest += 1
        let request = subtitleRequest
        selectedSubtitle = track; cues = []; subtitle = ""; subtitleError = nil
        guard let track else { return }
        do {
            let url = try await api.media(track.path)
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let captionText = String(data: data, encoding: .utf8) else { throw BackendError.media }
            guard active, request == subtitleRequest else { return }
            cues = Cue.parse(captionText)
            if cues.isEmpty { subtitleError = "No readable subtitle cues in this track." }
            tick()
        } catch {
            guard active, request == subtitleRequest else { return }
            subtitleError = "Subtitles unavailable. Choose another track or retry."
        }
    }
    private func installObservers() {
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        }
        if screenToken == nil {
            captured = UIScreen.main.isCaptured
            screenToken = NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.captured = UIScreen.main.isCaptured
                    if self.captured { self.pause() }
                }
            }
        }
    }
    private func load(index: Int, time: Double, autoplay: Bool) {
        guard entries.indices.contains(index), active else { return }
        if let endToken { NotificationCenter.default.removeObserver(endToken) }
        if let failToken { NotificationCenter.default.removeObserver(failToken) }
        status?.invalidate(); player.pause(); self.index = index
        seeking = true; subtitle = ""; nextHint = nil; ended = false
        let item = AVPlayerItem(asset: entries[index].1)
        player.replaceCurrentItem(with: item)
        endToken = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.active, self.player.currentItem === item else { return }
                if self.index + 1 < self.entries.count { self.load(index: self.index + 1, time: 0, autoplay: true) }
                else { self.ended = true; self.playing = false; self.position = self.length; self.subtitle = ""; self.nextHint = nil; UserDefaults.standard.removeObject(forKey: self.bookmarkKey); self.queueSave(position: 0, duration: self.entries[self.index].0.duration, completed: true) }
            }
        }
        failToken = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in guard let self, let item, self.player.currentItem === item else { return }; self.pause(); self.failure = "Playback interrupted. Retry to resume." }
        }
        status = item.observe(\.status, options: [.new]) { [weak self, weak item] _, _ in
            Task { @MainActor in guard let self, let item, self.player.currentItem === item, item.status == .failed else { return }; self.pause(); self.failure = "Playback interrupted. Retry to resume." }
        }
        let target = min(max(time.isFinite ? time : 0, 0), entries[index].0.duration)
        position = PlaybackTimeline.position(entries.map { $0.0 }, Cursor(kind: entries[index].0.kind, seconds: target)) ?? 0
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.active else { return }
                self.seeking = false
                if finished && autoplay && !self.captured { self.player.play(); self.playing = true }
                else { self.playing = false }
                self.tick()
            }
        }
    }
    func toggle() {
        if ended { seek(0); return }
        if playing { pause() }
        else if !captured { player.play(); playing = true }
    }
    func pause() { player.pause(); playing = false; nextHint = nil; checkpoint(force: true) }
    func seek(_ global: Double) {
        guard let cursor = PlaybackTimeline.target(entries.map { $0.0 }, global), let target = entries.firstIndex(where: { $0.0.kind == cursor.kind }) else { return }
        load(index: target, time: cursor.seconds, autoplay: playing || ended)
    }
    private func tick() {
        guard active, !seeking, !ended, entries.indices.contains(index) else { return }
        let local = player.currentTime().seconds
        guard local.isFinite, local >= 0 else { return }
        let segment = entries[index].0
        position = PlaybackTimeline.position(entries.map { $0.0 }, Cursor(kind: segment.kind, seconds: local)) ?? position
        nextHint = playing && failure == nil && !captured ? PlaybackTimeline.nextHint(kind: segment.kind, duration: segment.duration, position: local) : nil
        subtitle = segment.kind == .feature ? cues.filter { $0.start <= local && local < $0.end }.map(\.text).joined(separator: "\n") : ""
        checkpoint(force: false)
    }
    private func queueSave(position: Double, duration: Double, completed: Bool = false) {
        let previous = latestSave; let api = api; let id = title.id; let accountID = accountID
        latestSave = Task {
            await previous?.value
            try? await api.saveFeature(id, accountID: accountID, position: position, duration: duration, completed: completed)
        }
    }
    private func checkpoint(force: Bool) {
        guard !seeking, !ended, entries.indices.contains(index) else { return }
        let time = player.currentTime().seconds
        guard time.isFinite, time >= 0 else { return }
        let segment = entries[index].0
        let cursor = Cursor(kind: segment.kind, seconds: min(time, segment.duration))
        if let data = try? JSONEncoder().encode(cursor) { UserDefaults.standard.set(data, forKey: bookmarkKey) }
        if segment.kind == .feature && (force || Date().timeIntervalSince(lastSync) >= 10) {
            lastSync = Date(); queueSave(position: cursor.seconds, duration: segment.duration)
        }
    }
    func stop() {
        checkpoint(force: true); player.pause(); playing = false; active = false; generation += 1; subtitleRequest += 1; nextHint = nil
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        if let endToken { NotificationCenter.default.removeObserver(endToken); self.endToken = nil }
        if let failToken { NotificationCenter.default.removeObserver(failToken); self.failToken = nil }
        if let screenToken { NotificationCenter.default.removeObserver(screenToken); self.screenToken = nil }
        status?.invalidate(); status = nil; player.replaceCurrentItem(with: nil)
    }
}
struct Cue: Equatable {
    var start: Double; var end: Double; var text: String
    static func parse(_ input: String) -> [Cue] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return lines.components(separatedBy: "\n\n").compactMap { block in
            let rows = block.components(separatedBy: "\n")
            guard let i = rows.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = rows[i].components(separatedBy: "-->")
            guard timing.count == 2, let start = time(timing[0]), let end = time(timing[1]), end > start else { return nil }
            let caption = rows.dropFirst(i+1).joined(separator: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            return Cue(start: start, end: end, text: caption)
        }
    }
    private static func time(_ input: String) -> Double? {
        let value = input.trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces).first ?? ""
        let parts = value.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
        guard (2...3).contains(parts.count) else { return nil }
        return parts.reduce(0) { $0*60+$1 }
    }
}
final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> VideoLayerView {
        let view = VideoLayerView(); view.videoLayer.player = player; view.videoLayer.videoGravity = .resizeAspect; return view
    }
    func updateUIView(_ view: VideoLayerView, context: Context) { view.videoLayer.player = player }
}
@MainActor struct PlayerScreen: View {
    @ObservedObject var store: ViewerStore
    @State private var activeTitle: Title
    init(store: ViewerStore, title: Title) { self.store = store; _activeTitle = State(initialValue: title) }
    var body: some View {
        EpisodePlayerScreen(store: store, title: activeTitle, onNext: { activeTitle = $0 }).id(activeTitle.id)
    }
}
@MainActor struct EpisodePlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject var store: ViewerStore
    let title: Title
    @StateObject private var playback: Playback
    @State private var scrub: Double?
    @AppStorage("oaflix.autonext") private var autoNext = true
    let onNext: (Title) -> Void
    var nextEpisode: Title? { store.catalog.nextEpisode(after: title) }
    init(store: ViewerStore, title: Title, onNext: @escaping (Title) -> Void) {
        self.store = store; self.title = title; self.onNext = onNext
        _playback = StateObject(wrappedValue: Playback(api: store.api, title: title, catalog: store.catalog, accountID: store.account?.id ?? "guest"))
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !playback.captured { VideoSurface(player: playback.player).ignoresSafeArea() }
            if playback.captured { Text("Playback is paused while screen recording or mirroring is active.").multilineTextAlignment(.center).padding() }
            if playback.preparing { ProgressView().tint(accent).scaleEffect(1.4) }
            if let failure = playback.failure {
                VStack(spacing: 12) { Text(failure); Button("Retry") { Task { playback.stop(); await playback.prepare() } }.buttonStyle(.borderedProminent) }.padding().background(panel, in: RoundedRectangle(cornerRadius: 12))
            }
            VStack {
                HStack { Button { playback.stop(); dismiss() } label: { Image(systemName: "chevron.down").padding(12) }.accessibilityLabel("Close player"); Spacer(); Text(title.displayName).font(.headline); Spacer(); Menu {
                    Button("Off") { Task { await playback.selectSubtitle(nil) } }
                    ForEach(title.subtitle_tracks ?? [], id: \.path) { track in
                        Button { Task { await playback.selectSubtitle(track) } } label: {
                            if track == playback.selectedSubtitle { Label(track.label ?? track.language ?? "Subtitles", systemImage: "checkmark") }
                            else { Text(track.label ?? track.language ?? "Subtitles") }
                        }
                    }
                } label: { Image(systemName: playback.selectedSubtitle == nil ? "captions.bubble" : "captions.bubble.fill").padding(12) }.accessibilityLabel("Choose subtitles") }
                Spacer()
                if !playback.captured && !playback.preparing && playback.failure == nil {
                    Button { playback.toggle() } label: { Image(systemName: playback.ended ? "arrow.counterclockwise.circle.fill" : (playback.playing ? "pause.circle.fill" : "play.circle.fill")).font(.system(size: 52)).shadow(radius: 8) }.accessibilityLabel(playback.playing ? "Pause" : "Play")
                }
                Spacer()
                if let error = playback.subtitleError { Text(error).font(.caption).foregroundStyle(.secondary).padding(6) }
                if autoNext, let next = nextEpisode, let seconds = playback.nextHint, !playback.captured, scrub == nil {
                    Button { playback.stop(); onNext(next) } label: { Label("Next episode in \(seconds)", systemImage: "forward.end.fill").font(.subheadline.weight(.semibold)).padding(10).background(panel, in: Capsule()) }
                } else if playback.ended, let next = nextEpisode, !playback.captured {
                    Button { playback.stop(); onNext(next) } label: { Label("Next episode", systemImage: "forward.end.fill").padding(10).background(panel, in: Capsule()) }
                }
                if !playback.subtitle.isEmpty && !playback.captured {
                    Text(playback.subtitle).font(.system(size: 20, weight: .medium)).multilineTextAlignment(.center).foregroundStyle(.white).shadow(color: .black, radius: 3, x: 1, y: 2).padding(.horizontal, 20)
                }
                if playback.length > 0 {
                    Slider(value: Binding(get: { scrub ?? playback.position }, set: { scrub = $0 }), in: 0...max(0.01, playback.length), onEditingChanged: { editing in
                        if !editing, let target = scrub { playback.seek(target); scrub = nil }
                    }).tint(accent)
                    HStack { Text(clock(scrub ?? playback.position)); Spacer(); Text(clock(playback.length)) }.font(.caption.monospacedDigit())
                }
            }.padding(18).foregroundStyle(.white)
        }.task { await playback.prepare() }.onDisappear { playback.stop() }
            .onChange(of: phase) { newPhase in if newPhase != .active { playback.pause() } }
            .onChange(of: playback.ended) { ended in
                guard ended, autoNext, phase == .active, !playback.captured, playback.failure == nil, let next = nextEpisode else { return }
                playback.stop(); onNext(next)
            }
    }
    func clock(_ seconds: Double) -> String {
        let n = Int(max(seconds, 0)); return String(format: "%d:%02d", n/60, n%60)
    }
}
