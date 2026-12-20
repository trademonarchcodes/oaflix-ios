import SwiftUI

enum ViewerWalkthrough {
    static let steps = [
        WalkthroughStep("viewer.home-navigation", "section-opened"),
        WalkthroughStep("viewer.featured", "featured-opened"),
        WalkthroughStep("viewer.discover", "search-returned"),
        WalkthroughStep("viewer.details", "details-loaded"),
        WalkthroughStep("viewer.playback", "playing", "paused", "seek-completed"),
        WalkthroughStep("viewer.continue-watching", "resume-playing"),
        WalkthroughStep("viewer.downloads-reminders", "downloads-opened", "reminder-saved")
    ]
}
private struct ViewerHighlight: ViewModifier {
    @EnvironmentObject var guide: WalkthroughCoordinator
    @State private var appeared=false
    let step: String
    let visible: Bool
    let title: String
    let instruction: String
    func body(content: Content) -> some View {
        content.background {
            SpotlightAnchor(active: appeared && visible && guide.current?.id == step, completed: guide.complete,
                            title: "\(guide.number) of \(guide.total) · \(title)", instruction: instruction,
                            skip: { guide.skip() }, close: { guide.advance() })
        }.onAppear{appeared=true}.onDisappear{appeared=false}
    }
}
extension View {
    func viewerSpotlight(_ step: String, when visible: Bool=true,title:String,instruction:String) -> some View {
        modifier(ViewerHighlight(step:step,visible:visible,title:title,instruction:instruction))
    }
}
