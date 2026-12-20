import SwiftUI

/// The plan uses stable feature IDs: adding a new ID after an update queues
/// only that feature. Never use the build number as a completion key.
@MainActor final class WalkthroughCoordinator: ObservableObject {
    @Published private(set) var progress: WalkthroughProgress
    private let key: String
    private let defaults: UserDefaults
    init(account: String, role: String, steps: [WalkthroughStep], skippable: Bool, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "oaflix.walkthrough.v2." + role + "." + account
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(WalkthroughSnapshot.self, from: $0) } ?? .init()
        progress = WalkthroughProgress(steps: steps, skippable: skippable, snapshot: saved)
    }
    var current: WalkthroughStep? { progress.current }
    var complete: Bool { progress.canContinue }
    var skippable: Bool { progress.skippable }
    var number: Int { progress.steps.firstIndex(where: { $0.id == current?.id }).map { $0 + 1 } ?? progress.steps.count }
    var total: Int { progress.steps.count }

    func record(_ event: String, step: String) {
        var next = progress
        if !next.hasEvidence(event), next.record(stepID: step, successfulAction: event) { progress = next }
    }
    func advance() {
        var next = progress
        if next.advance() { progress = next; save() }
    }
    func skip() {
        var next = progress
        if next.skipRemaining() { progress = next; save() }
    }
    func replay() {
        var next = progress
        next.replay(); progress = next; save()
    }
    private func save() {
        if let data = try? JSONEncoder().encode(progress.snapshot) { defaults.set(data, forKey: key) }
    }
}
