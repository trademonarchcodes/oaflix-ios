import SwiftUI
import PhotosUI
import UIKit
import ImageIO

private func profileDate(_ raw: String?) -> String {
    guard let raw else { return "Unavailable" }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let fractional = iso.date(from: raw)
    iso.formatOptions = [.withInternetDateTime]
    guard let date = fractional ?? iso.date(from: raw) else { return "Unavailable" }
    return date.formatted(date: .abbreviated, time: .omitted)
}
private let viewerWebsite = URL(string: "https://oaflix.pages.dev")!
private let viewerDownload = URL(string: "https://oaflix.pages.dev/download.html")!

private struct ViewerAvatar: View {
    let remote: String?
    var preview: Data? = nil
    var size: CGFloat = 108
    var body: some View {
        Group {
            if let preview, let image = UIImage(data: preview) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let remote, let url = URL(string: remote), url.scheme == "https" {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { placeholder }
                }
            } else { placeholder }
        }.frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23))
            .accessibilityLabel("Profile photo")
    }
    private var placeholder: some View {
        ZStack {
            Color.white.opacity(0.09)
            Image(systemName: "person.crop.circle.fill").font(.system(size: size * 0.55)).foregroundStyle(.white.opacity(0.75))
        }
    }
}

@MainActor struct ViewerProfileView: View {
    @EnvironmentObject private var guide:WalkthroughCoordinator
    @ObservedObject var store: ViewerStore
    @State private var profile: ViewerProfile?
    @State private var loading = false
    @State private var failure: String?
    @State private var confirmSignOut = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 8) {
                    ViewerAvatar(remote: profile?.avatarURL)
                    Text(profile?.name ?? "OAFLIX Viewer").font(.title2.bold())
                    Text(profile?.email ?? store.account?.email ?? "Your OAFLIX account")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    NavigationLink {
                        EditViewerProfileView(store: store, initial: profile) { profile = $0 }
                    } label: {
                        Label("Edit profile", systemImage: "pencil").font(.subheadline.bold())
                            .padding(.vertical, 9).padding(.horizontal, 20)
                            .background(accent, in: Capsule())
                    }.buttonStyle(.plain)
                }.frame(maxWidth: .infinity).padding(22)
                    .background(panel, in: RoundedRectangle(cornerRadius: 22))
                if loading && profile == nil { ProgressView().tint(accent).padding(8) }
                if let failure {
                    HStack {
                        Text(failure).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Retry") { Task { await reload() } }.font(.caption.bold()).tint(accent)
                    }.padding(9)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text("YOUR PROFILE").font(.caption2.bold()).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        ViewerAvatar(remote: profile?.avatarURL, size: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile?.name ?? "Viewer profile").font(.subheadline.bold())
                            Text("Personal account").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 12))
                }.padding(.top, 8)
                NavigationLink { ViewerSettingsView(store: store) } label: { profileRow("App Settings", "Playback and preferences", "gearshape") }.buttonStyle(.plain)
                NavigationLink { ViewerAccountView(store: store, initial: profile) } label: { profileRow("Account & Security", "Manage your OAFLIX account", "person.badge.shield.checkmark") }.buttonStyle(.plain)
                NavigationLink { DownloadsView(store: store, library: store.downloads) } label: { profileRow("Downloads", "Watch saved movies and episodes offline", "arrow.down.circle") }.buttonStyle(.plain).viewerSpotlight("viewer.downloads-reminders",when:!guide.progress.hasEvidence("downloads-opened"),title:"Downloads",instruction:"Open your offline downloads library.")
                NavigationLink { ViewerAlertsView(store: store) } label: { profileRow("Notifications", "Release reminders and notification preferences", "bell") }.buttonStyle(.plain)
                NavigationLink { ViewerHistoryView(store: store) } label: { profileRow("Watch History", "Recently watched titles and resume", "clock.arrow.circlepath") }.buttonStyle(.plain)
                NavigationLink { ViewerHelpView() } label: { profileRow("Help & Support", "Email, WhatsApp, X and app guide", "questionmark.circle") }.buttonStyle(.plain)
                NavigationLink { ViewerFeedbackView(api: store.api) } label: { profileRow("Send Feedback", "Suggestions and reports", "envelope") }.buttonStyle(.plain)
                NavigationLink { ViewerCreatorView(api: store.api) } label: { profileRow("Become a Creator", "Apply to publish your work", "film") }.buttonStyle(.plain)
                NavigationLink { ViewerUpdatesView() } label: { profileRow("App Updates", "Version information and official updates", "arrow.up.circle") }.buttonStyle(.plain)
                Button { confirmSignOut = true } label: { profileRow("Sign Out", "Sign out of this device", "rectangle.portrait.and.arrow.right") }.buttonStyle(.plain)
                Text("OAFLIX  ·  VERSION \(appVersion)\nDeveloped by DEVLYON")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.vertical, 12)
            }.padding(16)
        }.background(ink).navigationTitle("Profile").navigationBarTitleDisplayMode(.inline)
            .task { await reload() }.refreshable { await reload() }
            .confirmationDialog("Sign out of OAFLIX?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await store.signOut() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("You will need to sign in again to access your account.") }
    }

    private func profileRow(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.bold())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
        }.foregroundStyle(.white).padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(panel, in: RoundedRectangle(cornerRadius: 11))
    }
    private func reload() async {
        guard !loading else { return }
        loading = true; failure = nil
        defer { loading = false }
        do { profile = try await store.api.viewerProfile() }
        catch { failure = error.localizedDescription }
    }
}

private var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development preview"
}
private var appBuild: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
}

@MainActor private struct EditViewerProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ViewerStore
    @State private var profile: ViewerProfile?
    @State private var name: String
    @State private var photo: PhotosPickerItem?
    @State private var jpeg: Data?
    @State private var busy = false
    @State private var message: String?
    let onSave: (ViewerProfile) -> Void

    init(store: ViewerStore, initial: ViewerProfile?, onSave: @escaping (ViewerProfile) -> Void) {
        self.store = store; self.onSave = onSave
        _profile = State(initialValue: initial)
        _name = State(initialValue: initial?.displayName ?? "")
    }
    var body: some View {
        Form {
            Section {
                HStack { Spacer(); ViewerAvatar(remote: profile?.avatarURL, preview: jpeg, size: 116); Spacer() }
                    .listRowBackground(Color.clear)
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Choose profile photo", systemImage: "photo.on.rectangle")
                }.disabled(busy)
                if jpeg != nil { Button("Remove selected photo", role: .destructive) { jpeg = nil; photo = nil } }
                TextField("Display name", text: $name).textContentType(.nickname).disabled(busy)
            } footer: { Text("Your photo is resized before upload. Your name and picture sync to your OAFLIX account.") }
            if let message { Section { Text(message).font(.caption).foregroundStyle(.secondary) } }
            Section {
                Button {
                    Task {
                        busy = true; message = nil
                        defer { busy = false }
                        do {
                            let updated = try await store.api.saveViewerProfile(name: name, jpeg: jpeg)
                            onSave(updated); dismiss()
                        } catch { message = error.localizedDescription }
                    }
                } label: {
                    HStack { Spacer(); if busy { ProgressView() } else { Text("Save Profile").bold() }; Spacer() }
                }.disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 100)
            }
        }.navigationTitle("Edit Profile")
            .task {
                guard profile == nil else { return }
                do {
                    let result = try await store.api.viewerProfile()
                    profile = result
                    if name.isEmpty { name = result.displayName }
                } catch { message = error.localizedDescription }
            }
            .onChange(of: photo) { item in
                guard let item else { return }
                Task {
                    busy = true; message = nil
                    defer { busy = false }
                    do {
                        guard let bytes = try await item.loadTransferable(type: Data.self),
                              let prepared = Self.thumbnail(bytes) else {
                            throw BackendError.authFailure("Could not prepare this photo. Choose another image.")
                        }
                        jpeg = prepared
                    } catch { message = error.localizedDescription }
                }
            }
    }
    private static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 768
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85)
    }
}

private struct ViewerSettingsView: View {
    @ObservedObject var store: ViewerStore
    @AppStorage("oaflix.downloadWifiOnly") private var wifiOnly = true
    @AppStorage("oaflix.downloadQuality") private var downloadQuality = PlayerQuality.standard.rawValue
    @AppStorage("oaflix.playerQuality") private var quality = PlayerQuality.auto.rawValue
    @AppStorage("oaflix.autonext") private var autoNext = true
    var body: some View {
        Form {
            Section("Playback") {
                Picker("Video quality", selection: $quality) {
                    ForEach(PlayerQuality.allCases) { value in Text(value.rawValue).tag(value.rawValue) }
                }
                GuidedFeature(id: "auto-next", title: "Episode playback", detail: "Auto next continues to the next available episode. Turn it off to choose episodes yourself.", instruction: "Change the highlighted switch if you want a different playback preference.", token: String(autoNext)) {
                    Toggle("Auto next episode", isOn: $autoNext)
                }
            }
            Section("Device") {
                Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                    Label("iOS app permissions", systemImage: "gear")
                }
            }
            Section("Downloads") {
                Toggle("Wi-Fi only", isOn: $wifiOnly)
                Picker("Download quality", selection: $downloadQuality) {
                    ForEach(PlayerQuality.allCases) { value in Text(value.rawValue).tag(value.rawValue) }
                }
                NavigationLink { DownloadsView(store: store, library: store.downloads) } label: { Text("Manage downloads") }
            }
            Section("Notifications") {
                NavigationLink { ViewerAlertsView(store: store) } label: { Text("Notification preferences") }
            }
        }.navigationTitle("App Settings")
    }
}

@MainActor private struct ViewerAccountView: View {
    @ObservedObject var store: ViewerStore
    @State private var profile: ViewerProfile?
    @State private var email = ""
    @State private var password = ""
    @State private var newPassword = ""
    @State private var confirmation = ""
    @State private var deleting = false
    @State private var deletePassword = ""
    @State private var busy = false
    @State private var message: String?
    init(store: ViewerStore, initial: ViewerProfile?) { self.store = store; _profile = State(initialValue: initial) }
    var body: some View {
        Form {
            Section("Your account") {
                LabeledContent("Current email", value: profile?.email ?? store.account?.email ?? "Unavailable")
                LabeledContent("Member since", value: profileDate(profile?.createdAt))
                LabeledContent("Version", value: appVersion)
            }
            Section {
                SecureField("Current password", text: $password).textContentType(.password)
                TextField("New email", text: $email).textContentType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                Button("Update email") {
                    let old = password, next = email
                    password = ""
                    perform {
                        try await store.api.updateViewerEmail(currentPassword: old, email: next)
                        email = ""
                        return "Confirmation email sent. Verify the new address before signing in with it."
                    }
                }.disabled(busy || password.isEmpty || !email.contains("@") || email.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(profile?.email ?? store.account?.email ?? "") == .orderedSame)
                SecureField("New password", text: $newPassword).textContentType(.newPassword)
                SecureField("Confirm new password", text: $confirmation).textContentType(.newPassword)
                Button("Update password") {
                    let old = password, next = newPassword
                    password = ""; newPassword = ""; confirmation = ""
                    perform {
                        try await store.api.updateViewerPassword(currentPassword: old, newPassword: next)
                        return "Password updated successfully."
                    }
                }.disabled(busy || password.isEmpty || newPassword.count < 8 || newPassword != confirmation)
            } header: { Text("Sign-in details") } footer: { Text("Confirm your existing password before making changes. A new email requires verification.") }
            if busy { Section { ProgressView().tint(accent) } }
            if let message { Section { Text(message).font(.subheadline) } }
            Section("Danger Zone") {
                Text("Permanently delete your Viewer account and associated saved data. This cannot be undone. Admin and creator accounts must contact support.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Delete my account", role: .destructive) { deletePassword = ""; deleting = true }.disabled(busy)
            }
        }.navigationTitle("Account & Security")
            .task {
                do { profile = try await store.api.viewerProfile() }
                catch { message = error.localizedDescription }
            }
            .sheet(isPresented: $deleting, onDismiss: { deletePassword = "" }) {
                NavigationStack {
                    Form {
                        Section {
                            Text("This permanently deletes your Viewer account, profile, watch history and My List. This cannot be undone.")
                            SecureField("Current password", text: $deletePassword).textContentType(.password)
                            Button("Delete permanently", role: .destructive) {
                                let confirmed = deletePassword
                                deletePassword = ""; deleting = false
                                perform {
                                    try await store.api.deleteViewerAccount(currentPassword: confirmed)
                                    await store.signOut()
                                    return "Your account has been deleted."
                                }
                            }.disabled(deletePassword.isEmpty || busy)
                        }
                    }.navigationTitle("Delete account").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { deleting = false } } }
                }
            }
    }
    private func perform(_ action: @escaping @MainActor () async throws -> String) {
        guard !busy else { return }
        busy = true; message = nil
        Task {
            defer { busy = false }
            do { message = try await action() }
            catch { message = error.localizedDescription }
        }
    }
}

@MainActor private struct ViewerHistoryView: View {
    @ObservedObject var store: ViewerStore
    @State private var history: [ViewerHistory] = []
    @State private var loading = true
    @State private var message: String?
    @State private var clear = false
    @State private var playing: Title?
    var body: some View {
        List {
            if loading { HStack { Spacer(); ProgressView().tint(accent); Spacer() } }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if !loading && history.isEmpty { Text("Titles you watch will appear here.").foregroundStyle(.secondary) }
            ForEach(history) { entry in
                if let title = store.catalog.titles.first(where: { $0.id == entry.id }) {
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink { DetailView(store: store, title: title) } label: {
                            HStack(spacing: 12) {
                                Poster(url: store.catalog.image(title)).frame(width: 52)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(title.displayName).font(.subheadline.bold())
                                    Text("Last watched \(profileDate(entry.lastWatched))").font(.caption).foregroundStyle(.secondary)
                                    if entry.progress > 0 {
                                        ProgressView(value: entry.progress).tint(accent)
                                    }
                                }
                            }
                        }
                        if store.catalog.available(title) && title.featurePath != nil {
                            Button { playing = title } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()) }
                                .buttonStyle(.borderless).tint(accent)
                        }
                    }.swipeActions {
                        Button(role: .destructive) { Task { await remove(entry.id) } } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
        }.navigationTitle("Watch History")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Clear all") { clear = true }.disabled(history.isEmpty || loading) } }
            .task { await reload() }.refreshable { await reload() }
            .confirmationDialog("Clear watch history?", isPresented: $clear, titleVisibility: .visible) {
                Button("Clear history and saved progress", role: .destructive) { Task { await remove(nil) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes the viewing history and saved progress from your OAFLIX account.") }
            .fullScreenCover(item: $playing, onDismiss: { Task { await reload() } }) { title in
                PlayerScreen(store: store, title: title)
            }
    }
    private func reload() async {
        loading = true; message = nil
        defer { loading = false }
        do { history = try await store.api.viewerHistory() }
        catch { message = error.localizedDescription }
    }
    private func remove(_ id: String?) async {
        do { try await store.api.removeViewerHistory(movieID: id); await reload() }
        catch { message = error.localizedDescription }
    }
}

private struct ViewerHelpView: View {
    @EnvironmentObject private var guide:WalkthroughCoordinator
    var body: some View {
        List {
            Section {
                Text("We're here for you.").font(.title2.bold())
                Text("Need help signing in, playing a video or managing your account?").foregroundStyle(.secondary)
            }
            Section("Get in touch") {
                Link(destination: URL(string: "mailto:oaflixofficial@gmail.com")!) { Label("Email support", systemImage: "envelope") }
                Link(destination: URL(string: "https://wa.me/2349135424851")!) { Label("WhatsApp support", systemImage: "message") }
                Link(destination: URL(string: "https://x.com/watchOAFLIX")!) { Label("Follow @watchOAFLIX", systemImage: "at") }
                Link(destination: viewerWebsite) { Label("OAFLIX website", systemImage: "globe") }
            }
            Section("Help Centre") {
                Button("Replay interactive walkthrough"){guide.replay()}
                NavigationLink {
                    FeatureHelpCentre(topics: [
                        ("Discover", "Use Discover to search titles or genres. Tap a poster to see details."),
                        ("My List", "Open a title and use My List. On the title page, Help can highlight the actual button until your saved status changes."),
                        ("Playback", "Tap Play or Resume; use the player controls for position, captions and orientation."),
                        ("Downloads", "Use Download on eligible titles, and manage saved copies from Profile."),
                        ("Release reminders", "On upcoming titles, tap Remind me. Manage notification preferences in Profile."),
                        ("Playback preferences", "Open Profile → App Settings. The Auto next help explains and highlights the switch.")
                    ])
                } label: { Label("Browse feature guides", systemImage: "questionmark.circle") }
            }
            Section("Quick answers") {
                Text("Signing in: Use your existing OAFLIX email and password. Verify your email if requested.")
                Text("Playback: Tap to show controls; double-tap left or right to skip five seconds.")
                Text("Rotation: Use the rotate control in the player to switch between supported orientations.")
                Text("Permissions: Photo access is requested only when choosing a profile picture.")
                Link("Manage iOS app settings", destination: URL(string: UIApplication.openSettingsURLString)!)
            }
        }.navigationTitle("Help & Support")
    }
}

@MainActor private struct ViewerFeedbackView: View {
    let api: Backend
    @State private var category = "general"
    @State private var subject = ""
    @State private var message = ""
    @State private var status: String?
    @State private var busy = false
    var body: some View {
        Form {
            Section("Feedback type") {
                Picker("Category", selection: $category) {
                    ForEach(["general", "suggestion", "problem", "playback", "account"], id: \.self) {
                        Text($0.capitalized).tag($0)
                    }
                }
            }
            Section("Tell us what you think") {
                TextField("Subject", text: $subject)
                TextEditor(text: $message).frame(minHeight: 110).accessibilityLabel("Your feedback")
            }
            if let status { Section { Text(status).font(.caption) } }
            Section {
                Button(busy ? "Sending…" : "Send feedback") {
                    Task {
                        busy = true; status = nil
                        defer { busy = false }
                        do {
                            try await api.sendViewerFeedback(category: category, subject: subject, message: message)
                            status = "Thank you. Your feedback has been sent to the OAFLIX team."
                            subject = ""; message = ""
                        } catch { status = error.localizedDescription }
                    }
                }.disabled(busy || subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.navigationTitle("Send Feedback")
    }
}

@MainActor private struct ViewerCreatorView: View {
    let api: Backend
    @State private var form = CreatorRequest()
    @State private var busy = false
    @State private var status: String?
    var body: some View {
        Form {
            Section("Your details") { TextField("Full name", text: $form.name).textContentType(.name) }
            Section("At least one contact method") {
                TextField("WhatsApp (optional)", text: $form.whatsapp).keyboardType(.phonePad)
                TextField("Call number (optional)", text: $form.phone).keyboardType(.phonePad)
                TextField("Email (optional)", text: $form.email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
            }
            Section("Your work") {
                Picker("Creator type", selection: $form.kind) {
                    ForEach(["movies", "videos", "both"], id: \.self) { Text($0.capitalized).tag($0) }
                }
                TextField("Portfolio URL (optional)", text: $form.portfolio).keyboardType(.URL).textInputAutocapitalization(.never)
                TextEditor(text: $form.introduction).frame(minHeight: 80).accessibilityLabel("Tell us about your work")
            }
            if let status { Section { Text(status).font(.caption) } }
            Section {
                Button(busy ? "Submitting…" : "Submit creator application") {
                    Task {
                        busy = true; status = nil
                        defer { busy = false }
                        do {
                            try await api.submitCreatorRequest(form)
                            status = "Your Creator application has been submitted. The OAFLIX team will contact you."
                            form = CreatorRequest()
                        } catch { status = error.localizedDescription }
                    }
                }.disabled(busy || !form.valid)
            }
        }.navigationTitle("Become a Creator")
    }
}
private struct ViewerUpdatesView: View {
    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Image("Brand").resizable().scaledToFit().frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("OAFLIX Viewer").font(.headline)
                        Text("Version \(appVersion) · Build \(appBuild)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("This is an iOS development preview. Official iPhone updates will use Apple's distribution service when a signed release is available.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Latest updates") {
                Link(destination: viewerDownload) { Label("Official OAFLIX downloads", systemImage: "arrow.down.circle") }
                Link(destination: URL(string: "https://appetize.io/login")!) { Label("Open Appetize testing dashboard", systemImage: "iphone") }
            }
        }.navigationTitle("App Updates")
    }
}
