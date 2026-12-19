import SwiftUI

struct LaunchIntro: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    let title: String
    var body: some View {
        ZStack {
            Color(red:8/255,green:8/255,blue:8/255).ignoresSafeArea()
            VStack(spacing: 13) {
                Image("Brand").resizable().scaledToFit().frame(width: 112,height: 112)
                    .scaleEffect(visible || reduceMotion ? 1 : 0.64)
                    .rotationEffect(.degrees(visible || reduceMotion ? 0 : -20))
                Text(title).font(.system(size:32,weight:.black,design:.rounded)).foregroundStyle(.white)
                    .opacity(visible || reduceMotion ? 1 : 0)
            }
        }.accessibilityLabel(title).onAppear {
            withAnimation(reduceMotion ? nil : .spring(response:0.62,dampingFraction:0.72)){ visible=true }
        }
    }
}
struct ViewerLaunchRoot<Content: View>: View {
    @State private var showIntro = true
    @ViewBuilder var content: Content
    var body: some View {
        ZStack {
            content.accessibilityHidden(showIntro)
            if showIntro { LaunchIntro(title:"OAFLIX").transition(.opacity).zIndex(1) }
        }.task {
            try? await Task.sleep(nanoseconds:1_200_000_000)
            withAnimation(.easeOut(duration:0.23)) {showIntro=false}
        }
    }
}
