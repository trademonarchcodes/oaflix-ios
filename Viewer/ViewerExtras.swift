import Foundation
import SwiftUI
import UserNotifications

enum ViewerAlerts {
    static func authorize() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
    }
    static func schedule(_ title: Title, owner: String) async {
        guard let date = title.releaseDate, date > Date() else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "OAFLIX release reminder"
        content.body = "\(title.title) is scheduled to become available."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: "oaflix.\(owner).release.\(title.id)", content: content, trigger: trigger))
    }
    static func cancel(_ id: String, owner: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["oaflix.\(owner).release.\(id)"])
    }
    static func clear(owner: String) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0.identifier.hasPrefix("oaflix.\(owner).") }.map(\.identifier))
        let delivered = await center.deliveredNotifications()
        center.removeDeliveredNotifications(withIdentifiers: delivered.filter { $0.request.identifier.hasPrefix("oaflix.\(owner).") }.map { $0.request.identifier })
    }
    static func notifyDownload(_ title: Title, owner: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Download complete"
        content.body = "\(title.displayName) is ready to watch offline."
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "oaflix.\(owner).download.\(title.id)", content: content, trigger: nil))
    }
}

struct PendingWatch: Codable, Equatable {
    let id: String
    let position: Double
    let duration: Double
    let completed: Bool
    let date: Date
}
@MainActor enum WatchQueue {
    static func key(_ owner: String) -> String { "oaflix.pendingWatch.\(owner)" }
    static func read(_ owner: String) -> [PendingWatch] {
        UserDefaults.standard.data(forKey: key(owner)).flatMap { try? JSONDecoder().decode([PendingWatch].self, from: $0) } ?? []
    }
    static func write(_ values: [PendingWatch], owner: String) {
        if values.isEmpty { UserDefaults.standard.removeObject(forKey: key(owner)) }
        else if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: key(owner)) }
    }
    static func put(_ value: PendingWatch, owner: String) {
        var entries = read(owner)
        entries.removeAll { $0.id == value.id }
        entries.append(value); write(entries, owner: owner)
    }
    static func remove(_ value: PendingWatch, owner: String) {
        write(read(owner).filter { $0 != value }, owner: owner)
    }
    static func merged(_ remote: [ViewerHistory], owner: String) -> [ViewerHistory] {
        var entries = remote
        for item in read(owner).sorted(by: { $0.date < $1.date }) {
            entries.removeAll { $0.id == item.id }
            if !item.completed {
                entries.insert(ViewerHistory(id: item.id, lastWatched: ISO8601DateFormatter().string(from: item.date), positionMS: Int(item.position * 1000), durationMS: Int(item.duration * 1000)), at: 0)
            }
        }
        return entries
    }
    static func flush(api: Backend, owner: String) async {
        for item in read(owner) {
            do {
                try await api.saveFeature(item.id, accountID: owner, position: item.position, duration: item.duration, completed: item.completed)
                remove(item, owner: owner)
            } catch { return }
        }
    }
}

struct DownloadControl: View {
    @ObservedObject var library: OfflineLibrary
    let title: Title
    let api: Backend
    @AppStorage("oaflix.downloadWifiOnly") private var wifiOnly = true
    @AppStorage("oaflix.downloadQuality") private var quality = PlayerQuality.standard.rawValue
    var body: some View {
        if let progress = library.progress[title.id] {
            HStack {
                ProgressView(value: progress).tint(accent)
                Button { library.cancel(title.id) } label: { Image(systemName: "xmark.circle").accessibilityLabel("Cancel download") }.buttonStyle(.plain)
            }
        } else if let _ = library.ready(title.id) {
            Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.subheadline)
        } else {
            Button {
                library.download(title, api: api, quality: PlayerQuality(rawValue: quality) ?? .standard, wifiOnly: wifiOnly)
            } label: {
                Label("Download", systemImage: "arrow.down.to.line").frame(maxWidth: .infinity).padding(10).background(panel, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain)
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var guide:WalkthroughCoordinator
    @ObservedObject var store: ViewerStore
    @ObservedObject var library: OfflineLibrary
    @State private var playing: Title?
    @State private var clearing = false
    var body: some View {
        List {
            Section {
                LabeledContent("Downloads storage", value: ByteCountFormatter.string(fromByteCount: library.bytes, countStyle: .file))
                Text("Available for 7 days after download. Keep this account signed in to watch offline.").font(.caption).foregroundStyle(.secondary)
            }
            if library.items.isEmpty && library.progress.isEmpty {
                Section { Text("No downloads yet. Open a movie or episode to download it.").foregroundStyle(.secondary) }
            }
            if !library.progress.isEmpty {
                Section("Downloading") {
                    ForEach(library.progress.keys.sorted(), id: \.self) { id in
                        VStack(alignment: .leading) {
                            Text(store.catalog.titles.first(where: { $0.id == id })?.displayName ?? "Video")
                            ProgressView(value: library.progress[id] ?? 0)
                            Button("Cancel", role: .destructive) { library.cancel(id) }
                        }
                    }
                }
            }
            Section("Saved videos") {
                ForEach(library.items) { item in
                    HStack {
                        Button {
                            if library.ready(item.id) != nil { playing = item.title }
                            else { library.open(for: store.account?.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title.displayName).font(.headline)
                                Text("\(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)) • expires \(item.expires.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                        Spacer()
                        Button(role: .destructive) { library.remove(item) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
                if !library.items.isEmpty { Button("Delete all downloads", role: .destructive) { clearing = true } }
            }
        }.navigationTitle("Downloads")
            .confirmationDialog("Delete all saved videos from this device?", isPresented: $clearing) { Button("Delete all", role: .destructive) { library.clear() } }
            .fullScreenCover(item: $playing, onDismiss: { Task { await store.refreshHistory() } }) { PlayerScreen(store: store, title: $0, offlineOnly: true) }
            .onAppear { library.open(for: store.account?.id);guide.record("downloads-opened",step:"viewer.downloads-reminders") }
            .alert("Downloads", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) { Button("OK") { library.error = nil } } message: { Text(library.error ?? "") }
    }
}

struct ViewerAlertsView: View {
    @ObservedObject var store: ViewerStore
    @State private var message: String?
    @State private var busy = false
    private var reminded: [Title] { store.catalog.titles.filter { store.reminders.contains($0.id) } }
    var body: some View {
        List {
            Section("Notification preferences") {
                ForEach(["new_releases", "downloads", "account"], id: \.self) { category in
                    Toggle(category == "new_releases" ? "Release reminders" : category == "downloads" ? "Download completion" : "Account updates",
                           isOn: Binding(get: { store.notificationPreferences[category] ?? true }, set: { enabled in
                        Task { await store.changeNotification(category, enabled: enabled) }
                    })).disabled(store.offlineMode)
                }
                Button("Enable device notifications") {
                    Task {
                        busy = true
                        let allowed = await ViewerAlerts.authorize()
                        message = allowed ? "Device notifications enabled." : "Allow OAFLIX notifications in iOS Settings."
                        if allowed { await store.scheduleReminders() }
                        busy = false
                    }
                }.disabled(busy)
                if let message { Text(message).font(.caption) }
                Text("Release reminders and download alerts work on this device. Remote account notifications require Apple push configuration.").font(.caption).foregroundStyle(.secondary)
            }
            Section("My release reminders") {
                if reminded.isEmpty { Text("No reminders set. Open a coming-soon title to add one.").foregroundStyle(.secondary) }
                ForEach(reminded) { title in
                    HStack {
                        NavigationLink { DetailView(store: store, title: title) } label: { Text(title.displayName) }
                        Button(role: .destructive) { Task { await store.toggleReminder(title) } } label: { Image(systemName: "bell.slash") }.buttonStyle(.borderless)
                    }
                }
            }
        }.navigationTitle("Notifications").refreshable { await store.reload() }
    }
}
