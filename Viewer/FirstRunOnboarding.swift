import SwiftUI
import Combine
import UserNotifications
import UIKit

struct FirstRunProgress: Codable, Equatable {
    var stage = 1
    var xOpened = false
    var xUnavailable = false
    var permissionsReviewed = false
    var settingsReviewed = false
    var tutorialStarted = false

    var finished: Bool { stage == 6 }
    var blocksApp: Bool { !finished && !(stage == 4 && tutorialStarted) }

    @discardableResult mutating func advance() -> Bool {
        let allowed: Bool
        switch stage {
        case 1: allowed = xOpened || xUnavailable
        case 2: allowed = permissionsReviewed
        case 3: allowed = settingsReviewed
        case 5: allowed = true
        default: allowed = false
        }
        if allowed { stage += 1 }
        return allowed
    }

    @discardableResult mutating func startTutorial() -> Bool {
        guard stage == 4, !tutorialStarted else { return false }
        tutorialStarted = true
        return true
    }

    @discardableResult mutating func tutorialFinished() -> Bool {
        guard stage == 4, tutorialStarted else { return false }
        stage = 5
        return true
    }
}

@MainActor final class FirstRunSession: ObservableObject {
    @Published private(set) var progress: FirstRunProgress
    private let defaults: UserDefaults
    private let key: String
    init(account: String, role: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "oaflix.firstRun.v1." + role + "." + account
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode(FirstRunProgress.self, from: data),
           (1...6).contains(saved.stage) {
            progress = saved
        } else {
            // A pre-existing walkthrough snapshot signifies an already established
            // local account. New feature IDs still run via its own coordinator.
            let existing = defaults.data(forKey: "oaflix.walkthrough.v2." + role + "." + account) != nil
            progress = FirstRunProgress(stage: existing ? 6 : 1)
        }
        save()
    }
    private func save() {
        if let data = try? JSONEncoder().encode(progress) { defaults.set(data, forKey: key) }
    }
    func update(_ action: (inout FirstRunProgress) -> Void) {
        var next = progress
        action(&next)
        if next != progress { progress = next; save() }
    }
}

/// Only the actual existing role-specific guide can finish the tutorial stage.
/// Once first-run is complete this gate stays out of the way, including updates.
@MainActor struct FirstRunGate<Content: View>: View {
    @StateObject private var session: FirstRunSession
    @ObservedObject var guide: WalkthroughCoordinator
    let role: String
    let enabled: Bool
    let onFinish: () -> Void
    let content: () -> Content
    init(account: String, role: String, guide: WalkthroughCoordinator, enabled: Bool = true,
         onFinish: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.role = role; self.enabled = enabled; self.guide = guide; self.content = content; self.onFinish = onFinish
        _session = StateObject(wrappedValue: FirstRunSession(account: account, role: role))
    }
    var body: some View {
        Group {
            if enabled && session.progress.blocksApp {
                FirstRunScreen(session: session, role: role, guideAvailable: guide.current != nil,
                               guideSkippable: guide.skippable, onFinish: onFinish)
            } else {
                content()
            }
        }
        .onChange(of: guide.current?.id) { _ in reconcileTutorial() }
        .onChange(of: session.progress) { _ in reconcileTutorial() }
        .onChange(of: enabled) { _ in reconcileTutorial() }
        .onAppear { reconcileTutorial() }
    }
    private func reconcileTutorial() {
        if enabled && guide.current == nil, session.progress.stage == 4, session.progress.tutorialStarted {
            session.update { _ = $0.tutorialFinished() }
        }
    }
}

@MainActor private struct FirstRunScreen: View {
    @ObservedObject var session: FirstRunSession
    let role: String
    let guideAvailable: Bool
    let guideSkippable: Bool
    let onFinish: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationStatus = "Checking notification permission…"
    private let muted = Color(white: 0.64)
    private var p: FirstRunProgress { session.progress }
    private var notificationsRelevant: Bool { role == "viewer" }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 22)
                    VStack(spacing: 0) {
                        switch p.stage {
                        case 1: welcome
                        case 2: permissions
                        case 3: settings
                        case 4: tutorial
                        default: complete
                        }
                        progressTracker.padding(.top, 29)
                    }
                    .padding(.horizontal, 24).padding(.vertical, 30)
                    .background(Color(white: 0.045), in: RoundedRectangle(cornerRadius: 30))
                    .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(Color(white: 0.12), lineWidth: 1) }
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 20)
                    Spacer(minLength: 22)
                }
                .frame(minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { if notificationsRelevant { await refreshNotifications() } }
        .onChange(of: scenePhase) { phase in
            if phase == .active && notificationsRelevant { Task { await refreshNotifications() } }
        }
    }
    private func heading(_ title: String, _ body: String) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 29, weight: .bold)).foregroundStyle(.white)
            Text(body).font(.subheadline).foregroundStyle(muted).lineSpacing(4)
        }.multilineTextAlignment(.center).padding(.top, 20).fixedSize(horizontal: false, vertical: true)
    }
    private func pill(_ label: String, primary: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 16, weight: .bold))
                .multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(primary ? Color.black : Color.white)
                .background(primary ? Color.white : Color(white: 0.13), in: Capsule())
        }.buttonStyle(.plain)
    }
    private func next(_ label: String = "Continue") -> some View {
        pill(label) {
            let wasFinal = p.stage == 5
            session.update { _ = $0.advance() }
            if wasFinal && session.progress.finished { onFinish() }
        }.padding(.top, 15)
    }
    private func symbol(_ name: String, color: Color = .white) -> some View {
        Image(systemName: name).font(.system(size: 48, weight: .medium)).foregroundStyle(color)
            .accessibilityHidden(true)
    }
    private var welcome: some View {
        VStack(spacing: 0) {
            FirstRunProfilePicture()
            heading("Welcome to OAFLIX", "Your next world of AI movies awaits. Join our community and stay connected.")
            pill(p.xOpened ? "✓  Opened X profile" : "X  Follow us on X") {
                guard let url = URL(string: "https://x.com/watchOAFLIX") else { return }
                // Save before handing off to X; roll back only if the OS
                // explicitly rejects the handoff. No follow is verified.
                let alreadyOpened = p.xOpened
                session.update { $0.xOpened = true; $0.xUnavailable = false }
                openURL(url) { accepted in
                    if !accepted {
                        DispatchQueue.main.async {
                            session.update { $0.xOpened = alreadyOpened; $0.xUnavailable = !alreadyOpened }
                        }
                    }
                }
            }.padding(.top, 24)
            Text("Follow @watchOAFLIX").font(.footnote).foregroundStyle(muted).padding(.top, 12)
            if p.xOpened {
                Label("Profile opened", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green).padding(.top, 10)
                next()
            } else if p.xUnavailable {
                Text("X could not be opened on this device.").font(.footnote).foregroundStyle(muted).padding(.top, 10)
                next("Continue without opening")
            }
        }
    }
    private var permissions: some View {
        VStack(spacing: 0) {
            symbol("bell.badge")
            heading("Make it yours", notificationsRelevant
                    ? "Choose whether OAFLIX can send reminders and download alerts. Sound is controlled by your device."
                    : role.hasPrefix("analyst")
                    ? "Pick only the videos you want to analyze. Speech recognition is requested when you choose to generate subtitles. No broad storage or sound permission is needed."
                    : "OAFLIX Studio uses its in-app inbox. Media is selected through the Files picker; there is no broad storage or sound permission to grant.")
            if notificationsRelevant {
                Text(notificationStatus).font(.footnote).foregroundStyle(muted).multilineTextAlignment(.center).padding(.top, 19)
                pill("Manage notifications") {
                    Task {
                        let settings = await UNUserNotificationCenter.current().notificationSettings()
                        if settings.authorizationStatus == .notDetermined {
                            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                        } else if settings.authorizationStatus == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                        session.update { $0.permissionsReviewed = true }
                        await refreshNotifications()
                    }
                }.padding(.top, 21)
            }
            pill(notificationsRelevant ? "Keep current permission" : "Review permissions", primary: !notificationsRelevant) {
                session.update { $0.permissionsReviewed = true }
            }.padding(.top, 10)
            if p.permissionsReviewed {
                Label("Permission choice recorded", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green).padding(.top, 12)
                next()
            }
        }
    }
    private var settings: some View {
        VStack(spacing: 0) {
            symbol("gearshape")
            heading("Review your settings", role == "viewer"
                    ? "Review the app's device settings. Playback, captions, volume and downloads are available inside OAFLIX."
                    : role.hasPrefix("studio")
                    ? "Review the app's device settings. Access to your selected files is managed by iOS."
                    : "Review the app's device settings. Your source video stays unchanged; files are selected individually.")
            pill("Open app settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url) { accepted in
                        if accepted { DispatchQueue.main.async { session.update { $0.settingsReviewed = true } } }
                    }
                }
            }.padding(.top, 24)
            pill("Keep current settings", primary: false) { session.update { $0.settingsReviewed = true } }.padding(.top, 10)
            if p.settingsReviewed {
                Label("Settings reviewed", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green).padding(.top, 12)
                next()
            }
        }
    }
    private var tutorial: some View {
        VStack(spacing: 0) {
            symbol("scope")
            heading("Learn by doing", !guideAvailable ? "Your role has no pending interactive walkthrough."
                    : guideSkippable ? "Follow the highlighted features at your own pace. You can skip and replay the guide from Help."
                    : "Practice the highlighted actions with the built-in sample video. Complete each real action to continue.")
            pill(guideAvailable ? "Start interactive walkthrough" : "Continue") {
                session.update {
                    if $0.startTutorial() && !guideAvailable { _ = $0.tutorialFinished() }
                }
            }.padding(.top, 24)
        }
    }
    private var complete: some View {
        VStack(spacing: 0) {
            symbol("checkmark.circle.fill", color: .green)
            heading("You're ready!", "Your setup is saved. You can revisit feature guidance in the app whenever you need it.")
            next("Enter OAFLIX")
        }
    }
    private var progressTracker: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { index in
                    Capsule().fill(index < p.stage ? Color.green : index == p.stage ? Color.white : Color(white: 0.24))
                        .frame(width: index == p.stage ? 25 : 8, height: 7)
                }
            }.accessibilityHidden(true)
            Text("STEP \(p.stage) OF 5").font(.caption.weight(.semibold)).tracking(0.7).foregroundStyle(muted)
        }
    }
    private func refreshNotifications() async {
        let notificationSettings = await UNUserNotificationCenter.current().notificationSettings()
        let status = notificationSettings.authorizationStatus
        notificationStatus = [.authorized, .provisional, .ephemeral].contains(status)
            ? "✓ Notifications enabled" : "Notifications are off. You can enable them later."
    }
}

private struct FirstRunProfilePicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false
    var body: some View {
        ZStack {
            Circle().fill(Color.black).frame(width: 144, height: 144)
            Image("OAFLIXXProfile").resizable().scaledToFill().frame(width: 132, height: 132)
                .clipShape(Circle()).accessibilityLabel("OAFLIX X account profile picture")
            Circle().stroke(Color(white: 0.20), lineWidth: 2.5)
                .frame(width: 150, height: 150)
            Circle().trim(from: 0, to: 0.28).stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: 150, height: 150).rotationEffect(.degrees(rotating ? 270 : -90))
                .accessibilityHidden(true)
                .onAppear {
                    if !reduceMotion { withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) { rotating = true } }
                }
        }.frame(width: 154, height: 154)
    }
}
