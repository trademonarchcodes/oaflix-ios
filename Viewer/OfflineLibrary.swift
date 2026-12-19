import Foundation
import SwiftUI
import AVFoundation
import UserNotifications

struct OfflineTitle: Codable, Identifiable {
    let title: Title
    let owner: String
    let folder: String
    let created: Date
    let expires: Date
    let bytes: Int64
    let feature: String
    let captions: [String: String]
    var id: String { title.id }
    func valid(for user: String, at date: Date = Date()) -> Bool { owner == user && date < expires }
}

enum OfflineError: LocalizedError {
    case unsupported, invalid, noSpace
    var errorDescription: String? {
        switch self {
        case .unsupported: return "This source is not a downloadable video file."
        case .invalid: return "The downloaded video could not be played."
        case .noSpace: return "Not enough device storage for this download."
        }
    }
}

@MainActor final class OfflineLibrary: ObservableObject {
    @Published private(set) var items: [OfflineTitle] = []
    @Published private(set) var progress: [String: Double] = [:]
    @Published var error: String?
    private var owner: String?
    private var jobs: [String: Task<Void, Never>] = [:]
    private let root: URL
    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ViewerDownloads", isDirectory: true)
    }
    private var manifest: URL { root.appendingPathComponent("index.json") }
    func open(for user: String?) {
        if owner != user {
            jobs.values.forEach { $0.cancel() }; jobs = [:]; progress = [:]; error = nil
        }
        owner = user
        guard let user else { items = []; return }
        let saved = readAll()
        let now = Date()
        for item in saved where item.expires <= now { try? FileManager.default.removeItem(at: folder(item)) }
        items = saved.filter { $0.valid(for: user, at: now) && FileManager.default.fileExists(atPath: file($0, $0.feature).path) }
        persist()
    }
    private func readAll() -> [OfflineTitle] {
        (try? Data(contentsOf: manifest)).flatMap { try? JSONDecoder().decode([OfflineTitle].self, from: $0) } ?? []
    }
    private func persist() {
        guard let owner else { return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var dir = root
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
            let rest = readAll().filter { $0.owner != owner && $0.expires > Date() }
            try JSONEncoder().encode(rest + items).write(to: manifest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { self.error = "Unable to save the download index." }
    }
    private func folder(_ item: OfflineTitle) -> URL { root.appendingPathComponent(item.folder, isDirectory: true) }
    func file(_ item: OfflineTitle, _ name: String) -> URL { folder(item).appendingPathComponent(name) }
    func ready(_ id: String) -> OfflineTitle? {
        guard let owner else { return nil }
        return items.first { $0.id == id && $0.valid(for: owner) && FileManager.default.fileExists(atPath: file($0, $0.feature).path) }
    }
    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    func remove(_ item: OfflineTitle) {
        guard item.owner == owner else { return }
        do { try FileManager.default.removeItem(at: folder(item)) }
        catch { if FileManager.default.fileExists(atPath: folder(item).path) { self.error = "Could not remove this download."; return } }
        items.removeAll { $0.id == item.id }; persist()
    }
    func clear() { for item in items { remove(item) } }
    func cancel(_ id: String) { jobs[id]?.cancel() }
    func download(_ title: Title, api: Backend, quality: PlayerQuality, wifiOnly: Bool) {
        guard let owner, title.approved, title.released, jobs[title.id] == nil, ready(title.id) == nil,
              let path = title.source(quality: quality) else { return }
        let id = title.id
        let folderName = UUID().uuidString
        let destination = root.appendingPathComponent(folderName, isDirectory: true)
        progress[id] = 0; error = nil
        jobs[id] = Task {
            var committed = false
            defer {
                if !committed { try? FileManager.default.removeItem(at: destination) }
                if self.owner == owner {
                    self.progress.removeValue(forKey: id); self.jobs.removeValue(forKey: id)
                }
            }
            do {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                var dir = destination
                var values = URLResourceValues(); values.isExcludedFromBackup = true
                try dir.setResourceValues(values)
                let remote = try await api.media(path)
                let ext = remote.pathExtension.lowercased()
                guard !["m3u8", "mpd"].contains(ext) else { throw OfflineError.unsupported }
                let filename = "video." + (["mp4","mov","m4v"].contains(ext) ? ext : "mp4")
                let local = destination.appendingPathComponent(filename)
                let size = try await OfflineTransfer.run(remote, destination: local, wifiOnly: wifiOnly) { [weak self] fraction in
                    Task { @MainActor in
                        guard self?.owner == owner, self?.progress[id] != nil else { return }
                        self?.progress[id] = fraction * 0.95
                    }
                }
                let asset = AVURLAsset(url: local)
                let duration = (try await asset.load(.duration)).seconds
                let playable = try await asset.load(.isPlayable)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                guard duration.isFinite, duration > 0, playable, !videoTracks.isEmpty else { throw OfflineError.invalid }
                var captions: [String: String] = [:]
                var total = size
                for (index, caption) in (title.subtitle_tracks ?? []).enumerated() {
                    try Task.checkCancellation()
                    let name = "caption-\(index).vtt"
                    do {
                        let url = try await api.media(caption.path)
                        let count = try await OfflineTransfer.run(url, destination: destination.appendingPathComponent(name), wifiOnly: wifiOnly) { _ in }
                        captions[caption.path] = name; total += count
                    } catch is CancellationError { throw CancellationError() }
                    catch { /* Playback remains available when an optional subtitle is unavailable. */ }
                }
                try Task.checkCancellation()
                guard self.owner == owner else { throw CancellationError() }
                let now = Date()
                let item = OfflineTitle(title: title, owner: owner, folder: folderName, created: now, expires: now.addingTimeInterval(7 * 86400), bytes: total, feature: filename, captions: captions)
                items.removeAll { $0.id == id }; items.append(item)
                persist()
                guard readAll().contains(where: { $0.id == id && $0.owner == owner && $0.folder == folderName }) else {
                    items.removeAll { $0.folder == folderName }
                    throw OfflineError.invalid
                }
                committed = true
                if UserDefaults.standard.bool(forKey: "oaflix.downloadNotifications.\(owner)") {
                    await ViewerAlerts.notifyDownload(title, owner: owner)
                }
            } catch {
                if !(error is CancellationError), self.owner == owner, !Task.isCancelled {
                    self.error = "Download failed: \(error.localizedDescription)"
                }
            }
        }
    }
}

// URLSession manages the transfer on disk; progress does not retain video bytes in memory.
private final class OfflineTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private var result: Result<Int64, Error>?
    private var continuation: CheckedContinuation<Int64, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private let lock = NSLock()
    private var cancelled = false
    init(destination: URL, progress: @escaping @Sendable (Double) -> Void) { self.destination = destination; self.progress = progress }
    static func run(_ url: URL, destination: URL, wifiOnly: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        let receiver = OfflineTransfer(destination: destination, progress: progress)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { receiver.start(url, wifiOnly: wifiOnly, continuation: $0) }
        }, onCancel: { receiver.cancel() })
    }
    private func start(_ url: URL, wifiOnly: Bool, continuation: CheckedContinuation<Int64, Error>) {
        lock.lock(); defer { lock.unlock() }
        if cancelled { continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = !wifiOnly
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.downloadTask(with: url)
        self.task = task; task.resume()
    }
    private func cancel() { lock.lock(); cancelled = true; task?.cancel(); lock.unlock() }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  !(response.mimeType ?? "").contains("mpegurl") else { throw OfflineError.unsupported }
            let size = (try location.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            guard size > 0 else { throw OfflineError.invalid }
            try FileManager.default.moveItem(at: location, to: destination)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
            result = .success(Int64(size))
        } catch { result = .failure(error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation; self.continuation = nil
        let wasCancelled = cancelled
        self.task = nil; self.session = nil
        lock.unlock()
        session.finishTasksAndInvalidate()
        if wasCancelled { continuation?.resume(throwing: CancellationError()) }
        else if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume(with: result ?? .failure(OfflineError.invalid)) }
    }
}
