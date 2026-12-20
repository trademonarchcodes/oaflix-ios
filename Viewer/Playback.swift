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
    @Published private(set) var walkthroughFeaturePlaying=false
    @Published private(set) var walkthroughUserSeekRevision=0
    @Published var ended = false
    @Published var captured = false
    @Published var subtitle = ""
    @Published var nextHint: Int?
    @Published var selectedSubtitle: SubtitleTrack?
    @Published private(set) var subtitleAutomatic = true
    @Published var subtitleError: String?
    @Published var sourceError: String?
    @Published private(set) var quality: PlayerQuality = PlayerQuality(rawValue: UserDefaults.standard.string(forKey: "oaflix.playerQuality") ?? "") ?? .auto
    @Published private(set) var selectedAudio: AudioTrack?
    @Published private(set) var changingSource = false
    @Published private(set) var speed: Double = 1
    @Published private(set) var volume: Double = 1
    @Published private(set) var buffering = false
    @Published private(set) var canSkipIntro = false
    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    private var subtitleRequest = 0
    private var entries: [(Segment, AVURLAsset)] = []
    private var index = 0
    private var observer: Any?
    private var endToken: NSObjectProtocol?
    private var failToken: NSObjectProtocol?
    private var status: NSKeyValueObservation?
    private var controlStatus: NSKeyValueObservation?
    private var sourceRequest = 0
    private var seekRequest = 0
    private var featureSourcePath: String?
    private var screenToken: NSObjectProtocol?
    private var active = false
    private var recordedView = false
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
    private let localDownload: OfflineTitle?
    private let localDirectory: URL?
    private let offlineOnly: Bool
    private let trailerPath: String?
    var isLocal: Bool { localDownload != nil }
    var isPreview: Bool { trailerPath != nil }
    var downloadedSubtitles: [SubtitleTrack] {
        if isPreview { return [] }
        if let record = localDownload { return (title.subtitle_tracks ?? []).filter { record.captions[$0.path] != nil } }
        return title.subtitle_tracks ?? []
    }
    init(api: Backend, title: Title, catalog: Catalog, accountID: String,
         localDownload: OfflineTitle? = nil, localDirectory: URL? = nil, offlineOnly: Bool = false, trailerPath: String? = nil) {
        self.api = api; self.title = title; self.catalog = catalog; self.accountID = accountID
        self.localDownload = localDownload; self.localDirectory = localDirectory; self.offlineOnly = offlineOnly; self.trailerPath = trailerPath
        self.bookmarkKey = "oaflix.resume.\(accountID).\(title.id)"
        self.selectedSubtitle = PlaybackSubtitlePolicy.automatic(downloadedSubtitles, languages: Locale.preferredLanguages)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true
    }
    func prepare() async {
        active = true; generation += 1
        let token = generation
        preparing = true; failure = nil; sourceError = nil; ended = false; buffering = true; canSkipIntro = false
        do {
            var paths: [(Segment.Kind, String)] = []
            if let trailerPath { paths.append((.feature, trailerPath)) }
            else if let record = localDownload, let directory = localDirectory {
                guard record.valid(for: accountID) else { throw BackendError.media }
                paths.append((.feature, directory.appendingPathComponent(record.feature).absoluteString))
            } else {
                guard !offlineOnly, catalog.available(title), let feature = title.source(quality: quality, audio: selectedAudio) else { throw BackendError.media }
                if let brand = catalog.intros.first(where: { $0.intro_kind == "brand" && $0.is_default == true }) { paths.append((.brand, brand.storage_path)) }
                if let creator = catalog.intros.first(where: { $0.id == title.intro_id && $0.intro_kind != "brand" }) { paths.append((.creator, creator.storage_path)) }
                paths.append((.feature, feature))
            }
            var assets: [(Segment, AVURLAsset)] = []
            for (kind, path) in paths {
                let url: URL
                if isLocal, let file = URL(string: path), file.isFileURL { url = file }
                else { url = try await api.media(path) }
                let asset = AVURLAsset(url: url)
                let duration = (try await asset.load(.duration)).seconds
                guard duration.isFinite, duration > 0 else { throw BackendError.media }
                assets.append((Segment(kind: kind, duration: duration), asset))
            }
            guard active, token == generation else { return }
            entries = assets
            featureSourcePath = paths.last?.1
            length = PlaybackTimeline.total(assets.map { $0.0 }) ?? 0
            let local = isPreview ? nil : UserDefaults.standard.data(forKey: bookmarkKey).flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) }
            let remote = local == nil && !isLocal && !isPreview ? (try? await api.watchPosition(title.id)) : nil
            guard active, token == generation else { return }
            let cursor = local ?? remote.map { Cursor(kind: .feature, seconds: $0) } ?? Cursor(kind: assets[0].0.kind, seconds: 0)
            let startIndex = entries.firstIndex(where: { $0.0.kind == cursor.kind }) ?? 0
            installObservers()
            preparing = false
            load(index: startIndex, time: cursor.kind == entries[startIndex].0.kind ? cursor.seconds : 0, autoplay: true)
            if !recordedView && !isPreview && !isLocal {
                recordedView = true
                let api = api, id = title.id, owner = accountID
                Task { try? await api.recordViewerView(id, accountID: owner) }
            }
            await selectSubtitle(selectedSubtitle, automatic: subtitleAutomatic)
        } catch {
            guard active, generation == token else { return }
            preparing = false; buffering = false; failure = error.localizedDescription
        }
    }
    func selectSubtitle(_ track: SubtitleTrack?, automatic: Bool = false) async {
        subtitleRequest += 1
        let request = subtitleRequest
        selectedSubtitle = track; subtitleAutomatic = automatic; cues = []; subtitle = ""; subtitleError = nil
        guard let track else { return }
        do {
            let data: Data
            if let record = localDownload, let directory = localDirectory, let name = record.captions[track.path] {
                data = try Data(contentsOf: directory.appendingPathComponent(name))
            } else {
                guard !isLocal && !isPreview else { throw BackendError.media }
                let url = try await api.media(track.path)
                let (body, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BackendError.media }
                data = body
            }
            guard let captionText = String(data: data, encoding: .utf8) else { throw BackendError.media }
            guard active, request == subtitleRequest else { return }
            cues = Cue.parse(captionText)
            if cues.isEmpty { subtitleError = "No readable subtitle cues in this track." }
            tick()
        } catch {
            guard active, request == subtitleRequest else { return }
            subtitleError = "Subtitles unavailable. Choose another track or retry."
        }
    }
    func setSpeed(_ rate: Double) {
        guard Self.speeds.contains(rate) else { return }
        speed = rate
        if playing && !seeking && !captured && !ended { player.rate = Float(speed) }
    }
    func setVolume(_ level: Double) {
        guard level.isFinite else { return }
        volume = min(max(level, 0), 1)
        player.volume = Float(volume)
    }
    func setQuality(_ value: PlayerQuality) async { await switchSource(quality: value, audio: selectedAudio) }
    func setAudio(_ value: AudioTrack?) async { await switchSource(quality: quality, audio: value) }
    private func switchSource(quality newQuality: PlayerQuality, audio: AudioTrack?) async {
        guard !isLocal, !isPreview, active, !preparing, !changingSource, let featureIndex = entries.firstIndex(where: { $0.0.kind == .feature }),
              let path = title.source(quality: newQuality, audio: audio) else { return }
        sourceRequest += 1
        let request = sourceRequest
        sourceError = nil; changingSource = true
        defer { if request == sourceRequest { changingSource = false } }
        do {
            if path != featureSourcePath {
                let asset = AVURLAsset(url: try await api.media(path))
                let duration = (try await asset.load(.duration)).seconds
                guard duration.isFinite, duration > 0 else { throw BackendError.media }
                if audio != nil {
                    // An alternate-language source must be a playable video, not a bare audio file.
                    let tracks = try await asset.loadTracks(withMediaType: .video)
                    guard !tracks.isEmpty else { throw BackendError.media }
                }
                guard active, request == sourceRequest else { return }
                let wasPlaying = playing
                let wasEnded = ended
                let current = seeking ? (PlaybackTimeline.target(entries.map { $0.0 }, position)?.seconds ?? 0) : player.currentTime().seconds
                quality = newQuality; selectedAudio = audio; featureSourcePath = path
                entries[featureIndex] = (Segment(kind: .feature, duration: duration), asset)
                length = PlaybackTimeline.total(entries.map { $0.0 }) ?? length
                if index == featureIndex && !wasEnded {
                    load(index: featureIndex, time: current, autoplay: wasPlaying)
                } else if wasEnded { position = length }
            } else {
                guard active, request == sourceRequest else { return }
                quality = newQuality; selectedAudio = audio
                if index == featureIndex { player.currentItem?.preferredPeakBitRate = quality.peakBitRate }
            }
            UserDefaults.standard.set(quality.rawValue, forKey: "oaflix.playerQuality")
        } catch {
            guard active, request == sourceRequest else { return }
            sourceError = "Could not switch this source. The previous video is still selected."
        }
    }
    func skipIntro() {
        guard !isPreview, entries.indices.contains(index), !seeking else { return }
        let segment = entries[index].0
        guard let target = PlaybackTimeline.skipTarget(kind: segment.kind, duration: segment.duration,
                    position: player.currentTime().seconds, introStart: title.intro_start_seconds, introEnd: title.intro_end_seconds),
              let global = PlaybackTimeline.position(entries.map { $0.0 }, target) else { return }
        seek(global)
    }
    func seekRelative(_ delta: Double) { seek(position + delta) }
    private func installObservers() {
        if controlStatus == nil {
            controlStatus = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.updateBuffering() }
            }
        }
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
    private func load(index: Int, time: Double, autoplay: Bool, userSeek:Bool=false) {
        guard entries.indices.contains(index), active else { return }
        if let endToken { NotificationCenter.default.removeObserver(endToken) }
        if let failToken { NotificationCenter.default.removeObserver(failToken) }
        status?.invalidate(); player.pause(); self.index = index
        seeking = true; subtitle = ""; nextHint = nil; canSkipIntro = false; ended = false
        let item = AVPlayerItem(asset: entries[index].1)
        if entries[index].0.kind == .feature { item.preferredPeakBitRate = quality.peakBitRate }
        player.replaceCurrentItem(with: item)
        endToken = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.active, self.player.currentItem === item else { return }
                if self.index + 1 < self.entries.count { self.load(index: self.index + 1, time: 0, autoplay: self.playing && !self.captured) }
                else { self.ended = true; self.playing = false; self.buffering = false; self.canSkipIntro = false; self.position = self.length; self.subtitle = ""; self.nextHint = nil; if !self.isPreview { UserDefaults.standard.removeObject(forKey: self.bookmarkKey); self.queueSave(position: 0, duration: self.entries[self.index].0.duration, completed: true) } }
            }
        }
        failToken = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in guard let self, let item, self.player.currentItem === item else { return }; self.pause(); self.failure = "Playback interrupted. Retry to resume." }
        }
        status = item.observe(\.status, options: [.new]) { [weak self, weak item] _, _ in
            Task { @MainActor in guard let self, let item, self.player.currentItem === item, item.status == .failed else { return }; self.pause(); self.failure = "Playback interrupted. Retry to resume." }
        }
        seekItem(item, time: time, autoplay: autoplay, userSeek:userSeek)
    }
    private func updateBuffering() {
        buffering = preparing || seeking || (playing && player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
    }
    private func seekItem(_ item: AVPlayerItem, time: Double, autoplay: Bool, userSeek:Bool=false) {
        seekRequest += 1
        let request = seekRequest
        let target = min(max(time.isFinite ? time : 0, 0), entries[index].0.duration)
        seeking = true; ended = false; playing = autoplay && !captured; subtitle = ""; canSkipIntro = false; nextHint = nil
        player.pause()
        position = PlaybackTimeline.position(entries.map { $0.0 }, Cursor(kind: entries[index].0.kind, seconds: target)) ?? 0
        updateBuffering()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.active, self.seekRequest == request else { return }
                self.seeking = false
                if finished && userSeek { self.walkthroughUserSeekRevision+=1 }
                if finished && self.playing && !self.captured { self.player.rate = Float(self.speed) }
                else { self.playing = false }
                self.updateBuffering(); self.tick()
            }
        }
    }
    func toggle() {
        guard active, !captured, !preparing, failure == nil else { return }
        if ended { seek(0); return }
        if playing { pause() }
        else {
            playing = true
            if !seeking { player.rate = Float(speed) }
            updateBuffering()
        }
    }
    func pause() { player.pause(); playing = false; walkthroughFeaturePlaying=false; nextHint = nil; updateBuffering(); checkpoint(force: true) }
    func seek(_ global: Double) {
        guard active, !captured,
              let cursor = PlaybackTimeline.target(entries.map { $0.0 }, global),
              let target = entries.firstIndex(where: { $0.0.kind == cursor.kind }) else { return }
        let autoplay = playing || ended
        if target == index, let item = player.currentItem {
            seekItem(item, time: cursor.seconds, autoplay: autoplay, userSeek:true)
        } else {
            load(index: target, time: cursor.seconds, autoplay: autoplay, userSeek:true)
        }
    }
    private func tick() {
        guard active, !seeking, !ended, entries.indices.contains(index) else { return }
        let local = player.currentTime().seconds
        guard local.isFinite, local >= 0 else { return }
        let segment = entries[index].0
        let actuallyPlaying = !isPreview && segment.kind == .feature && player.timeControlStatus == .playing
        if walkthroughFeaturePlaying != actuallyPlaying {walkthroughFeaturePlaying=actuallyPlaying}
        position = PlaybackTimeline.position(entries.map { $0.0 }, Cursor(kind: segment.kind, seconds: local)) ?? position
        canSkipIntro = PlaybackTimeline.skipTarget(kind: segment.kind, duration: segment.duration, position: local, introStart: title.intro_start_seconds, introEnd: title.intro_end_seconds) != nil
        nextHint = playing && failure == nil && !captured ? PlaybackTimeline.nextHint(kind: segment.kind, duration: segment.duration, position: local) : nil
        subtitle = segment.kind == .feature ? cues.filter { $0.start <= local && local < $0.end }.map(\.text).joined(separator: "\n") : ""
        checkpoint(force: false)
    }
    private func queueSave(position: Double, duration: Double, completed: Bool = false) {
        guard !isPreview else { return }
        let previous = latestSave; let api = api; let id = title.id; let accountID = accountID
        let pending = PendingWatch(id: id, position: position, duration: duration, completed: completed, date: Date())
        WatchQueue.put(pending, owner: accountID)
        if isLocal { return }
        latestSave = Task {
            await previous?.value
            do {
                try await api.saveFeature(id, accountID: accountID, position: position, duration: duration, completed: completed)
                WatchQueue.remove(pending, owner: accountID)
            } catch { /* Keep the checkpoint queued until the next successful reload. */ }
        }
    }
    private func checkpoint(force: Bool) {
        guard !isPreview, !seeking, !ended, entries.indices.contains(index) else { return }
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
        checkpoint(force: true); player.pause(); playing = false; active = false; generation += 1; subtitleRequest += 1; sourceRequest += 1; seekRequest += 1; nextHint = nil; changingSource = false; buffering = false; seeking = false; canSkipIntro = false
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        if let endToken { NotificationCenter.default.removeObserver(endToken); self.endToken = nil }
        if let failToken { NotificationCenter.default.removeObserver(failToken); self.failToken = nil }
        if let screenToken { NotificationCenter.default.removeObserver(screenToken); self.screenToken = nil }
        status?.invalidate(); status = nil; controlStatus?.invalidate(); controlStatus = nil; player.replaceCurrentItem(with: nil)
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
