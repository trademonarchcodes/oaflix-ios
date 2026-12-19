import SwiftUI

/// Optional practice on a real feature, with a dimmed spotlight and confirmed completion.
struct GuidedFeature<Content: View>: View {
    let id: String
    let title: String
    let detail: String
    let instruction: String
    let token: String?
    private let control: Content
    @State private var expanded = false
    @State private var practising = false
    @State private var done = false
    @State private var baseline: String?

    init(id: String, title: String, detail: String, instruction: String, token: String?, @ViewBuilder content: () -> Content) {
        self.id = id
        self.title = title
        self.detail = detail
        self.instruction = instruction
        self.token = token
        self.control = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(accent)
                Spacer()
                Button(expanded ? "Hide help" : "Help") {
                    expanded.toggle()
                    if !expanded { practising = false }
                }.buttonStyle(.borderless).font(.caption)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                    if practising { Text(instruction).font(.caption.weight(.semibold)).foregroundStyle(accent) }
                    if done { Text("Action completed.").font(.caption).foregroundStyle(accent) }
                    Button(practising ? "Stop practice" : "Try it") {
                        if practising { practising = false }
                        else { baseline = token; done = false; practising = true }
                    }.buttonStyle(.borderless).font(.caption.weight(.semibold))
                }.padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            control.background {
                SpotlightAnchor(active: practising, completed: done, title: title, instruction: instruction) { practising = false }
            }
        }.onAppear {
            let key = "oaflix.feature.hint.v1." + id
            if !UserDefaults.standard.bool(forKey: key) {
                expanded = true
                UserDefaults.standard.set(true, forKey: key)
            }
        }.onChange(of: token) { value in
            if practising, let value, value != baseline { done = true }
        }
    }
}

struct FeatureHelpCentre: View {
    let topics: [(String, String)]
    var body: some View {
        List {
            Section {
                Text("Explore feature explanations at any time. Help buttons beside supported controls let you practise on the real screen. Nothing is required before using the app.").foregroundStyle(.secondary)
            }
            ForEach(topics.indices, id: \.self) { index in
                Section(topics[index].0) { Text(topics[index].1) }
            }
        }.navigationTitle("Help Centre")
    }
}
