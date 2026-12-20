import AVFoundation
import SwiftUI
import UIKit

final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    func makeUIView(context: Context) -> VideoLayerView {
        let view = VideoLayerView()
        view.backgroundColor = .black
        updateUIView(view, context: context)
        return view
    }
    func updateUIView(_ view: VideoLayerView, context: Context) {
        view.videoLayer.player = player
        view.videoLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}

@MainActor struct PlayerScreen: View {
    @ObservedObject var store: ViewerStore
    private let offlineOnly: Bool
    private let trailerPath: String?
    @State private var activeTitle: Title
    @State private var preferLandscape = true
    @State private var originalBrightness: CGFloat?
    init(store: ViewerStore, title: Title, offlineOnly: Bool = false, trailerPath: String? = nil) {
        self.store = store; self.offlineOnly = offlineOnly; self.trailerPath = trailerPath
        _activeTitle = State(initialValue: title)
    }
    var body: some View {
        EpisodePlayerScreen(store: store, title: activeTitle, offlineOnly: offlineOnly, trailerPath: trailerPath, preferLandscape: $preferLandscape, onNext: { activeTitle = $0 })
            .id(activeTitle.id)
            .background(PlayerOrientationAnchor().frame(width: 0, height: 0))
            .statusBarHidden(true)
            .onAppear {
                if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
                PlayerOrientation.request(.landscape)
            }
            .onChange(of: preferLandscape) { wide in
                PlayerOrientation.request(wide ? .landscape : .portrait)
            }
            .onDisappear {
                if let originalBrightness { UIScreen.main.brightness = originalBrightness }
                PlayerOrientation.request(.portrait)
            }
    }
}

private enum PlayerMenu: String, Identifiable {
    case quality = "Video quality", subtitles = "Subtitles", audio = "Audio", speed = "Playback speed"
    var id: String { rawValue }
}

@MainActor struct EpisodePlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var guide:WalkthroughCoordinator
    @Environment(\.scenePhase) private var phase
    @ObservedObject var store: ViewerStore
    let title: Title
    @Binding var preferLandscape: Bool
    @StateObject private var playback: Playback
    @State private var scrub: Double?
    @State private var controlsVisible = true
    @State private var locked = false
    @State private var zoomed = false
    @State private var menu: PlayerMenu?
    @State private var feedback = ""
    @State private var feedbackRevision = 0
    @State private var controlsRevision = 0
    @State private var brightness = Double(UIScreen.main.brightness)
    @State private var advancing = false
    @AppStorage("oaflix.autonext") private var autoNext = true
    let onNext: (Title) -> Void
    var nextEpisode: Title? {
        guard !playback.isPreview, let next = store.catalog.nextEpisode(after: title) else { return nil }
        if playback.isLocal && store.downloads.ready(next.id) == nil { return nil }
        return next
    }
    private var ready: Bool { !playback.preparing && playback.failure == nil && playback.length > 0 && !playback.captured }
    private var visible: Bool { controlsVisible && !locked && !playback.captured }
    private var hideKey: String {
        "\(controlsRevision)-\(visible)-\(playback.playing)-\(playback.buffering)-\(scrub != nil)-\(menu != nil)-\(ready)"
    }
    init(store: ViewerStore, title: Title, offlineOnly: Bool = false, trailerPath: String? = nil, preferLandscape: Binding<Bool>, onNext: @escaping (Title) -> Void) {
        self.store = store
        self.title = title
        _preferLandscape = preferLandscape
        self.onNext = onNext
        let record = trailerPath == nil ? store.downloads.ready(title.id) : nil
        let directory = record.map { store.downloads.file($0, $0.feature).deletingLastPathComponent() }
        _playback = StateObject(wrappedValue: Playback(api: store.api, title: title, catalog: store.catalog, accountID: store.account?.id ?? "guest", localDownload: record, localDirectory: directory, offlineOnly: offlineOnly || store.offlineMode, trailerPath: trailerPath))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                if !playback.captured {
                    VideoSurface(player: playback.player, fill: zoomed).ignoresSafeArea()
                    gestureLayer
                }
                if visible {
                    LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 70).frame(maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea().allowsHitTesting(false)
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 125).frame(maxHeight: .infinity, alignment: .bottom)
                        .ignoresSafeArea().allowsHitTesting(false)
                }

                if visible && ready && !playback.buffering {
                    HStack(spacing: 34) {
                        roundControl("gobackward.5", name: "Back 5 seconds", large: false) { seekBy(-5) }
                        roundControl(playback.ended ? "arrow.counterclockwise" : (playback.playing ? "pause.fill" : "play.fill"),
                                     name: playback.ended ? "Replay" : (playback.playing ? "Pause" : "Play"), large: true) {
                            let wasPlaying=playback.walkthroughFeaturePlaying
                            playback.toggle(); showControls()
                            if wasPlaying && !playback.playing {guide.record("paused",step:"viewer.playback")}
                        }
                        roundControl("goforward.5", name: "Forward 5 seconds", large: false) { seekBy(5) }
                    }.viewerSpotlight("viewer.playback",title:"Player controls",instruction:"Let the movie play, tap Pause, then tap the forward or back control to seek.")
                        .viewerSpotlight("viewer.continue-watching",when:guide.complete,title:"Resume playback",instruction:"The movie resumed successfully.")
                }

                if !feedback.isEmpty && !locked && !playback.captured {
                    Text(feedback).font(.subheadline.bold()).monospacedDigit()
                        .padding(.horizontal, 15).padding(.vertical, 9)
                        .background(.black.opacity(0.8), in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .center)
                        .offset(y: visible && ready ? -72 : 0)
                        .allowsHitTesting(false)
                }

                if playback.captured {
                    VStack(spacing: 12) {
                        Image(systemName: "rectangle.slash").font(.largeTitle)
                        Text("Playback paused while screen recording or mirroring is active.")
                            .font(.headline).multilineTextAlignment(.center)
                    }.padding(20)
                } else if playback.preparing || (playback.buffering && playback.failure == nil) {
                    ProgressView().tint(accent).scaleEffect(1.3).accessibilityLabel("Loading video")
                } else if let failure = playback.failure {
                    VStack(spacing: 12) {
                        Text(failure).multilineTextAlignment(.center)
                        if !locked {
                            Button("Retry") {
                                playback.stop()
                                showControls()
                                Task { await playback.prepare() }
                            }.buttonStyle(.borderedProminent).tint(accent)
                        }
                    }.padding(18).frame(maxWidth: 320).background(panel, in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(spacing: 0) {
                    if locked {
                        HStack {
                            Button { locked = false; showControls() } label: {
                                Label("Unlock", systemImage: "lock.open.fill").font(.subheadline.bold())
                                    .padding(10).background(.black.opacity(0.7), in: Capsule())
                            }.accessibilityLabel("Unlock player controls")
                            Spacer()
                        }.padding(.top, 4)
                    } else if visible || playback.captured {
                        topBar
                    } else if !playback.captured {
                        HStack { watermark; Spacer() }.padding(.top, 8).allowsHitTesting(false)
                    }
                    Spacer(minLength: 0)
                    bottomStack(wide: geometry.size.width > geometry.size.height)
                }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)

                if let menu, !locked && !playback.captured {
                    Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { closeMenu() }
                    menuPanel(menu, maxHeight: max(100, geometry.size.height - 32))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.white)
            .buttonStyle(.plain)
        }
        .background(Color.black.ignoresSafeArea())
        .task { await playback.prepare() }
        .task(id: hideKey) {
            guard guide.current?.id != "viewer.playback", guide.current?.id != "viewer.continue-watching", visible, ready, playback.playing, !playback.buffering, scrub == nil, menu == nil else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
        .task(id: feedbackRevision) {
            guard !feedback.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled { feedback = "" }
        }
        .onChange(of:playback.walkthroughFeaturePlaying) { active in
            if active {
                guide.record("playing",step:"viewer.playback")
                if store.history.contains(where:{$0.id==title.id && $0.progress>0 && $0.progress<0.98}) {
                    guide.record("resume-playing",step:"viewer.continue-watching")
                }
            }
        }
        .onChange(of:playback.walkthroughUserSeekRevision){_ in
            if !playback.isPreview {guide.record("seek-completed",step:"viewer.playback")}
        }
        .onChange(of:guide.current?.id){id in
            if id=="viewer.continue-watching" || id=="viewer.downloads-reminders" {dismiss()}
        }
        .onDisappear { playback.stop() }
        .onChange(of: phase) { newPhase in if newPhase != .active { playback.pause() } }
        .onChange(of: playback.playing) { playing in if !playing { showControls() } }
        .onChange(of: playback.sourceError) { error in if error != nil { showControls() } }
        .onChange(of: playback.captured) { active in if active { menu = nil; showControls() } }
        .onChange(of: playback.ended) { ended in
            guard ended, autoNext, phase == .active, !playback.captured, playback.failure == nil, let next = nextEpisode else { return }
            advance(next)
        }
    }

    private var gestureLayer: some View {
        HStack(spacing: 0) {
            PlayerGestureZone(onTap: toggleControls, onDoubleTap: { seekBy(-5) }, value: brightness) { value in
                brightness = min(max(value, 0.1), 1)
                UIScreen.main.brightness = CGFloat(brightness)
                showFeedback("Brightness \(Int((brightness * 100).rounded()))%")
            }
            PlayerGestureZone(onTap: toggleControls, onDoubleTap: { seekBy(5) }, value: playback.volume) { value in
                playback.setVolume(value)
                showFeedback("Volume \(Int((playback.volume * 100).rounded()))%")
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(ready && !locked && menu == nil)
        .accessibilityHidden(true)
    }

    private var watermark: some View {
        Image("Brand").resizable().scaledToFit().frame(width: 32, height: 32).opacity(0.85)
            .accessibilityLabel("OAFLIX")
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { playback.stop(); dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 20, weight: .bold))
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Close player")
            watermark
            VStack(alignment: .leading, spacing: 2) {
                Text(title.displayName).font(.headline).lineLimit(1)
                Text(title.playbackLabel).font(.caption).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                if let warnings = title.content_warnings, !warnings.isEmpty {
                    Text(warnings.prefix(3).joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.yellow).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !playback.captured {
                Button {
                    preferLandscape.toggle()
                    showControls()
                } label: {
                    Image(systemName: "iphone.landscape").font(.title3)
                        .frame(width: 40, height: 44)
                }.accessibilityLabel(preferLandscape ? "Switch to portrait" : "Switch to landscape")
                Button {
                    zoomed.toggle()
                    showControls()
                } label: {
                    Image(systemName: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.title3).frame(width: 40, height: 44)
                }.accessibilityLabel(zoomed ? "Fit video" : "Fill screen")
                Button {
                    locked = true; controlsVisible = false; menu = nil; feedback = ""
                } label: {
                    Image(systemName: "lock.fill").font(.title3).frame(width: 40, height: 44)
                }.accessibilityLabel("Lock player controls")
            }
        }
    }

    @ViewBuilder private func bottomStack(wide: Bool) -> some View {
        VStack(spacing: 5) {
            if !locked && ready && scrub == nil {
                HStack {
                    Spacer()
                    if visible && playback.canSkipIntro {
                        Button {
                            playback.skipIntro()
                            showControls()
                        } label: {
                            Label("Skip intro", systemImage: "forward.end.fill").font(.caption.bold())
                                .padding(.horizontal, 13).padding(.vertical, 9)
                                .background(accent, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    if let next = nextEpisode, (playback.nextHint != nil || playback.ended) {
                        Button { advance(next) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(autoNext && playback.nextHint != nil ? "UP NEXT · \(playback.nextHint ?? 0)s" : "UP NEXT")
                                    .font(.caption2.bold()).foregroundStyle(accent)
                                Label(next.playbackLabel + "  ·  Play now", systemImage: "forward.end.fill")
                                    .font(.caption.bold()).lineLimit(1)
                            }.padding(9).background(panel, in: RoundedRectangle(cornerRadius: 8))
                        }.accessibilityLabel("Play next: \(next.displayName)")
                    }
                }
            }
            if !playback.subtitle.isEmpty && !playback.captured {
                Text(playback.subtitle)
                    .font(.system(size: wide ? 21 : 19, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 2, x: 1, y: 2)
                    .shadow(color: .black, radius: 2, x: -1, y: 0)
                    .lineLimit(3).minimumScaleFactor(0.8)
                    .frame(maxWidth: wide ? 650 : 420)
                    .padding(.horizontal, 12).padding(.bottom, visible ? 3 : 9)
                    .accessibilityLabel(playback.subtitle)
                    .allowsHitTesting(false)
            }
            if visible && ready {
                if let error = playback.sourceError ?? playback.subtitleError {
                    Text(error).font(.caption2).foregroundStyle(.yellow).multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { min(max(scrub ?? playback.position, 0), playback.length) },
                                          set: { scrub = $0; showControls() }),
                           in: 0...max(0.01, playback.length),
                           onEditingChanged: { editing in
                        if editing { if scrub == nil { scrub = playback.position }; showControls() }
                        else if let target = scrub { playback.seek(target); scrub = nil; showControls() }
                    })
                    .tint(accent).accessibilityLabel("Playback progress")
                    Text("\(clock(scrub ?? playback.position)) / \(clock(playback.length))")
                        .font(.caption2.monospacedDigit()).fixedSize()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        if !playback.isLocal && !playback.isPreview { optionButton("QUALITY", playback.quality.rawValue, .quality) }
                        optionButton("SUBS", playback.subtitleAutomatic ? "Auto" : (playback.selectedSubtitle?.label ?? playback.selectedSubtitle?.language ?? "Off"), .subtitles)
                        if !playback.isLocal && !playback.isPreview { optionButton("AUDIO", playback.selectedAudio?.displayLabel ?? "Original", .audio) }
                        optionButton("SPEED", speedLabel(playback.speed), .speed)
                        if nextEpisode != nil {
                            Button {
                                autoNext.toggle()
                                showControls()
                            } label: {
                                Label("AUTO NEXT", systemImage: autoNext ? "checkmark.square.fill" : "square")
                                    .font(.caption2.bold()).foregroundStyle(autoNext ? accent : .white)
                            }.accessibilityLabel(autoNext ? "Auto next on" : "Auto next off")
                            if let next = nextEpisode {
                                Button { advance(next) } label: {
                                    Label("NEXT", systemImage: "forward.end.fill").font(.caption.bold())
                                }.accessibilityLabel("Next: \(next.displayName)")
                            }
                        }
                    }.padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func optionButton(_ title: String, _ value: String, _ option: PlayerMenu) -> some View {
        Button {
            menu = option
            showControls()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption2.bold())
                Text(value).font(.caption2).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
            }.frame(minWidth: 46, alignment: .leading)
        }
        .disabled(playback.changingSource && (option == .audio || option == .quality))
        .accessibilityLabel("\(title): \(value)")
    }

    private func menuPanel(_ option: PlayerMenu, maxHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(option.rawValue).font(.headline)
                Spacer()
                Button { closeMenu() } label: { Image(systemName: "xmark").padding(8) }.accessibilityLabel("Close options")
            }
            ScrollView {
                VStack(spacing: 4) {
                    switch option {
                    case .quality:
                        ForEach(PlayerQuality.allCases) { value in
                            choice(value.rawValue, selected: playback.quality == value) {
                                closeMenu()
                                Task { await playback.setQuality(value) }
                            }
                        }
                        if playback.selectedAudio != nil {
                            Text("This alternate-language video uses its own source.").font(.caption2).foregroundStyle(.secondary)
                        } else if (title.playback_sources ?? []).count < 2 {
                            Text("The available quality depends on the uploaded source.").font(.caption2).foregroundStyle(.secondary)
                        }
                    case .subtitles:
                        choice("Auto", selected: playback.subtitleAutomatic) {
                            closeMenu()
                            Task {
                                let track = PlaybackSubtitlePolicy.automatic(playback.downloadedSubtitles, languages: Locale.preferredLanguages)
                                await playback.selectSubtitle(track, automatic: true)
                            }
                        }
                        choice("Off", selected: !playback.subtitleAutomatic && playback.selectedSubtitle == nil) { closeMenu(); Task { await playback.selectSubtitle(nil) } }
                        if playback.downloadedSubtitles.isEmpty {
                            Text("No subtitles were uploaded for this title.").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(playback.downloadedSubtitles, id: \.path) { track in
                            choice(track.label ?? track.language ?? "Subtitles", selected: !playback.subtitleAutomatic && track == playback.selectedSubtitle) {
                                closeMenu()
                                Task { await playback.selectSubtitle(track) }
                            }
                        }
                    case .audio:
                        choice("Original", selected: playback.selectedAudio == nil) { closeMenu(); Task { await playback.setAudio(nil) } }
                        ForEach(title.audio_tracks ?? [], id: \.path) { track in
                            choice(track.displayLabel, selected: track == playback.selectedAudio) {
                                closeMenu()
                                Task { await playback.setAudio(track) }
                            }
                        }
                        if (title.audio_tracks ?? []).isEmpty {
                            Text("No alternate-language videos were uploaded.").font(.caption).foregroundStyle(.secondary)
                        }
                    case .speed:
                        ForEach(Playback.speeds, id: \.self) { value in
                            choice(speedLabel(value), selected: playback.speed == value) {
                                playback.setSpeed(value)
                                closeMenu()
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: 320, maxHeight: min(330, maxHeight))
        .background(panel, in: RoundedRectangle(cornerRadius: 14))
        .padding(12)
    }

    private func choice(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(text).font(.subheadline)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(accent) }
            }.padding(.vertical, 9).padding(.horizontal, 6).contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func roundControl(_ symbol: String, name: String, large: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: large ? 32 : 25, weight: .semibold))
                .frame(width: large ? 70 : 48, height: large ? 70 : 48)
                .background(.black.opacity(0.6), in: Circle())
        }.accessibilityLabel(name)
    }

    private func showControls() { controlsVisible = true; controlsRevision += 1 }
    private func toggleControls() {
        guard !locked else { return }
        controlsVisible.toggle()
        controlsRevision += 1
    }
    private func closeMenu() { menu = nil; showControls() }
    private func showFeedback(_ value: String) { feedback = value; feedbackRevision += 1 }
    private func seekBy(_ delta: Double) {
        guard ready, !locked else { return }
        playback.seekRelative(delta)
        showControls()
        showFeedback(delta < 0 ? "−5 seconds" : "+5 seconds")
    }
    private func advance(_ next: Title) {
        guard !advancing, !playback.captured else { return }
        advancing = true
        playback.stop()
        onNext(next)
    }
    private func speedLabel(_ rate: Double) -> String { String(format: "%gx", rate) }
    private func clock(_ seconds: Double) -> String {
        let n = seconds.isFinite ? Int(max(0, seconds)) : 0
        return n >= 3600 ? String(format: "%d:%02d:%02d", n/3600, n/60%60, n%60) : String(format: "%d:%02d", n/60, n%60)
    }
}

private struct PlayerGestureZone: View {
    let onTap: () -> Void
    let onDoubleTap: () -> Void
    let value: Double
    let onDrag: (Double) -> Void
    @State private var dragStart: Double?
    var body: some View {
        GeometryReader { proxy in
            Color.clear.contentShape(Rectangle())
                .gesture(TapGesture(count: 2).onEnded { _ in onDoubleTap() }
                    .exclusively(before: TapGesture().onEnded { _ in onTap() }))
                .simultaneousGesture(DragGesture(minimumDistance: 14)
                    .onChanged { gesture in
                        guard abs(gesture.translation.height) > abs(gesture.translation.width) else { return }
                        if dragStart == nil { dragStart = value }
                        let change = -Double(gesture.translation.height / max(1, proxy.size.height))
                        onDrag((dragStart ?? value) + change)
                    }
                    .onEnded { _ in dragStart = nil })
        }
    }
}
