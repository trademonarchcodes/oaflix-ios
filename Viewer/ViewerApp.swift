import SwiftUI

let accent = Color(red: 229/255, green: 9/255, blue: 20/255)
let ink = Color(red: 8/255, green: 8/255, blue: 8/255)
let panel = Color(red: 24/255, green: 24/255, blue: 24/255)

@MainActor final class ViewerStore: ObservableObject {
    let api = Backend()
    @Published var account: Account?
    @Published var catalog = Catalog()
    @Published var likes: Set<String> = []
    @Published var busy = false
    @Published var restoring = true
    @Published var error: String?
    func restore() async {
        defer { restoring = false }
        do {
            account = try await api.restore()
            if account != nil { await reload() }
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult func signIn(_ email: String, _ password: String) async -> Bool {
        guard !busy else { return false }
        busy = true; error = nil
        defer { busy = false }
        do { account = try await api.signIn(email: email, password: password); await reload(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func reload() async {
        error = nil
        do { catalog = try await api.catalog(); likes = try await api.likes() }
        catch { self.error = error.localizedDescription }
    }
    func toggle(_ id: String) async {
        do {
            let enabled = !likes.contains(id)
            try await api.setLike(id, enabled)
            if enabled { likes.insert(id) } else { likes.remove(id) }
        } catch { self.error = error.localizedDescription }
    }
    func signOut() async { await api.signOut(); account = nil; catalog = Catalog(); likes = []; error = nil }
}
@main struct OAFLIXApp: App {
    @UIApplicationDelegateAdaptor(ViewerAppDelegate.self) private var appDelegate
    @StateObject private var store = ViewerStore()
    var body: some Scene {
        WindowGroup {
            Group {
                if store.restoring { ZStack { ink.ignoresSafeArea(); ProgressView().tint(accent) } }
                else if store.account == nil { SignInView(store: store) }
                else { MainTabs(store: store) }
            }
            .preferredColorScheme(.dark).tint(accent)
            .task { await store.restore() }
        }
    }
}
struct SignInView: View {
    @ObservedObject var store: ViewerStore
    @State private var email = ""
    @State private var password = ""
    @State private var showPassword = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image("Brand").resizable().scaledToFit().frame(width: 90, height: 90)
                Text("OAFLIX").font(.system(size: 40, weight: .black)).foregroundStyle(accent)
                Text("Welcome back").font(.largeTitle.bold())
                Text("Sign in with your existing OAFLIX account.").foregroundStyle(.secondary)
                TextField("Email address", text: $email).textContentType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress).padding().background(panel, in: RoundedRectangle(cornerRadius: 10))
                HStack {
                    Group {
                        if showPassword {
                            TextField("Password", text: $password).textInputAutocapitalization(.never).autocorrectionDisabled()
                        } else {
                            SecureField("Password", text: $password).textContentType(.password)
                        }
                    }
                    Button { showPassword.toggle() } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                    }.accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }.padding().background(panel, in: RoundedRectangle(cornerRadius: 10))
                if let error = store.error { Text(error).foregroundStyle(.red).font(.callout) }
                Button {
                    Task { if await store.signIn(email.trimmingCharacters(in: .whitespacesAndNewlines), password) { password = "" } }
                } label: { ZStack { Text("Sign in").fontWeight(.bold).opacity(store.busy ? 0 : 1); if store.busy { ProgressView().tint(.white) } }.frame(maxWidth: .infinity).padding().background(accent, in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(.white) }
                    .disabled(store.busy || email.isEmpty || password.isEmpty)
                Link("Create an account or reset password", destination: URL(string: "https://oaflix.pages.dev/auth.html")!).font(.footnote)
            }.padding(26).padding(.top, 42)
        }.background(ink)
    }
}
struct MainTabs: View {
    @ObservedObject var store: ViewerStore
    @AppStorage("oaflix.autonext") private var autoNext = true
    @State private var selected = "Home"
    @State private var query = ""
    var body: some View {
        TabView(selection: $selected) {
            NavigationStack {
                HomeView(store: store)
                    .navigationTitle("OAFLIX")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            HStack(spacing: 7) {
                                Image("Brand").resizable().scaledToFit().frame(width: 25, height: 25)
                                    .accessibilityHidden(true)
                                Text("OAFLIX").font(.headline)
                            }
                        }
                    }
            }
                .tabItem { Label("Home", systemImage: "house.fill") }.tag("Home")
            NavigationStack { TitleGrid(store: store, titles: store.catalog.titles.filter { $0.kind == "short_clip" && store.catalog.available($0) }, heading: "Shorts") }
                .tabItem { Label("Shorts", systemImage: "play.rectangle") }.tag("Shorts")
            NavigationStack {
                TitleGrid(store: store, titles: store.catalog.titles.filter { t in t.kind != "episode" && (query.isEmpty || t.title.localizedCaseInsensitiveContains(query) || (t.genres ?? []).contains(where: { $0.localizedCaseInsensitiveContains(query) })) }, heading: "Discover")
                    .searchable(text: $query, prompt: "Search titles or genres")
            }.tabItem { Label("Discover", systemImage: "magnifyingglass") }.tag("Discover")
            NavigationStack { TitleGrid(store: store, titles: store.catalog.titles.filter { store.likes.contains($0.id) }, heading: "My List") }
                .tabItem { Label("My List", systemImage: "heart") }.tag("My List")
            NavigationStack {
                List {
                    Section("Account") { Text(store.account?.email ?? "OAFLIX account"); Button("Sign out", role: .destructive) { Task { await store.signOut() } } }
                    Section("Playback") { Toggle("Auto Next Episode", isOn: $autoNext) }
                    Section("App") { Text("OAFLIX Viewer • iOS development preview"); Link("OAFLIX website", destination: URL(string: "https://oaflix.pages.dev")!) }
                }.navigationTitle("Profile")
            }.tabItem { Label("Profile", systemImage: "person.crop.circle") }.tag("Profile")
        }
        .alert("OAFLIX", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("Retry") { Task { await store.reload() } }
            Button("Dismiss", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}
struct Poster: View {
    let url: URL?
    var wide = false
    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else { ZStack { panel; Image(systemName: "film").foregroundStyle(.secondary) } }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(wide ? 16/9 : 2/3, contentMode: .fit)
        .clipped().clipShape(RoundedRectangle(cornerRadius: 9))
    }
}
struct Tile: View {
    let title: Title
    @ObservedObject var store: ViewerStore
    var body: some View {
        NavigationLink {
            DetailView(store: store, title: title)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Poster(url: store.catalog.image(title))
                Text(title.title).font(.caption.weight(.semibold)).lineLimit(2).foregroundStyle(.white)
            }
        }.buttonStyle(.plain)
    }
}
struct TitleGrid: View {
    @ObservedObject var store: ViewerStore
    let titles: [Title]
    let heading: String
    var body: some View {
        ScrollView {
            if titles.isEmpty { Text("No titles available").foregroundStyle(.secondary).padding(30) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 13)], alignment: .leading, spacing: 16) {
                ForEach(titles) { Movie in Tile(title: Movie, store: store) }
            }.padding()
        }.background(ink).navigationTitle(heading).refreshable { await store.reload() }
    }
}
struct HomeView: View {
    @ObservedObject var store: ViewerStore
    var mainTitles: [Title] { store.catalog.titles.filter { ["movie", "series"].contains($0.kind) && store.catalog.available($0) } }
    var hero: Title? { store.catalog.titles.first(where: { $0.is_featured == true && ["movie", "series"].contains($0.kind) }) ?? mainTitles.first }
    var genres: [String] {
        var seen = Set<String>()
        return mainTitles.flatMap { $0.genres ?? [] }.filter { seen.insert($0.lowercased()).inserted }.sorted()
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(genres, id: \.self) { genre in
                        NavigationLink { TitleGrid(store: store, titles: mainTitles.filter { ($0.genres ?? []).contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) }, heading: genre) } label: {
                            Text(genre).font(.subheadline).padding(.vertical, 9).padding(.horizontal, 15)
                                .background(panel, in: Capsule()).foregroundStyle(.white)
                        }
                    }}.padding(.horizontal)
                }
                if let hero {
                    NavigationLink { DetailView(store: store, title: hero) } label: {
                        ZStack(alignment: .bottomLeading) {
                            Poster(url: store.catalog.image(hero, wide: true), wide: true)
                            LinearGradient(colors: [.clear, .black.opacity(0.95)], startPoint: .top, endPoint: .bottom)
                            VStack(alignment: .leading, spacing: 10) {
                                Text(hero.title).font(.title.bold())
                                Text((hero.genres ?? []).joined(separator: "  ·  ")).font(.caption)
                                Label(store.catalog.available(hero) ? "Watch" : "Coming soon", systemImage: "play.fill").font(.subheadline.bold()).padding(10).background(accent, in: RoundedRectangle(cornerRadius: 7))
                            }.padding(17)
                        }.clipped().foregroundStyle(.white)
                    }.buttonStyle(.plain)
                }
                rail("Coming Soon", store.catalog.titles.filter { ["movie", "series"].contains($0.kind) && !store.catalog.available($0) })
                rail("OAFLIX Shorts", store.catalog.titles.filter { $0.kind == "short_clip" && store.catalog.available($0) })
                rail("OAFLIX Animation", store.catalog.titles.filter { $0.kind == "animation" && store.catalog.available($0) })
                rail("Sermons", store.catalog.titles.filter { $0.kind == "sermon" && store.catalog.available($0) })
                rail("Courses", store.catalog.titles.filter { $0.kind == "course" && store.catalog.available($0) })
                rail("Recently Added", Array(mainTitles.prefix(12)))
                rail("My List", store.catalog.titles.filter { store.likes.contains($0.id) })
                if store.catalog.titles.isEmpty { Text("Your catalog will appear here. Pull down to refresh.").foregroundStyle(.secondary).padding() }
            }.padding(.vertical)
        }.background(ink).refreshable { await store.reload() }
    }
    @ViewBuilder func rail(_ name: String, _ titles: [Title]) -> some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(name).font(.headline)
                    Spacer()
                    NavigationLink { TitleGrid(store: store, titles: titles, heading: name) } label: { Image(systemName: "chevron.right").padding(6) }
                        .accessibilityLabel("View all \(name)")
                }.padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) { ForEach(titles.prefix(12)) { title in Tile(title: title, store: store).frame(width: 112) } }.padding(.horizontal)
                }
            }
        }
    }
}
struct DetailView: View {
    @ObservedObject var store: ViewerStore
    let title: Title
    @State private var playing: Title?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Poster(url: store.catalog.image(title, wide: true), wide: true)
                Text(title.displayName).font(.largeTitle.bold())
                Text(([title.content_rating].compactMap { $0 } + (title.genres ?? [])).joined(separator: " · ")).foregroundStyle(.secondary)
                if title.kind != "series", let _ = title.featurePath, store.catalog.available(title) {
                    Button { playing = title } label: { Label("Play / Resume", systemImage: "play.fill").fontWeight(.bold).frame(maxWidth: .infinity).padding().background(accent, in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(.white) }
                }
                Button { Task { await store.toggle(title.id) } } label: { Label(store.likes.contains(title.id) ? "In My List" : "My List", systemImage: store.likes.contains(title.id) ? "checkmark" : "plus").frame(maxWidth: .infinity).padding().background(panel, in: RoundedRectangle(cornerRadius: 10)) }
                Text(title.synopsis ?? "").font(.body)
                if !store.catalog.available(title) { Text("Coming soon").foregroundStyle(accent) }
                ForEach(store.catalog.children(title)) { episode in
                    Button { playing = episode } label: {
                        HStack {
                            Poster(url: store.catalog.image(episode, wide: true), wide: true).frame(width: 125)
                            VStack(alignment: .leading) { Text("S\(episode.season_number ?? 1) · E\(episode.episode_number ?? 1)").font(.caption); Text(episode.displayName).bold() }
                            Spacer(); Image(systemName: "play.circle")
                        }.padding(.vertical, 6)
                    }.buttonStyle(.plain)
                }
            }.padding()
        }.background(ink).navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(item: $playing) { selected in PlayerScreen(store: store, title: selected) }
    }
}
