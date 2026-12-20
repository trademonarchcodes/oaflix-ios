import SwiftUI
import Combine

let accent = Color(red: 229/255, green: 9/255, blue: 20/255)
let ink = Color(red: 8/255, green: 8/255, blue: 8/255)
let panel = Color(red: 24/255, green: 24/255, blue: 24/255)

@MainActor final class ViewerStore: ObservableObject {
    let api = Backend()
    let downloads = OfflineLibrary()
    @Published var account: Account?
    @Published var catalog = Catalog()
    @Published var likes: Set<String> = []
    @Published var busy = false
    @Published var restoring = true
    @Published var error: String?
    @Published var offlineMode = false
    @Published var history: [ViewerHistory] = []
    @Published var reminders: Set<String> = []
    @Published var notificationPreferences: [String: Bool] = [:]
    func restore() async {
        defer { restoring = false }
        do {
            account = try await api.restore()
            if let account { downloads.open(for: account.id); await reload() }
        } catch let failure as URLError {
            if [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(failure.code),
               let cached = await api.cachedOfflineAccount() {
                downloads.open(for: cached.id)
                if !downloads.items.isEmpty { account = cached; showOffline(); return }
                downloads.open(for: nil)
            }
            self.error = failure.localizedDescription
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult func signIn(_ email: String, _ password: String) async -> Bool {
        guard !busy else { return false }
        busy = true; error = nil
        defer { busy = false }
        do {
            account = try await api.signIn(email: email, password: password)
            downloads.open(for: account?.id); await reload(); return true
        } catch { self.error = error.localizedDescription; return false }
    }
    private func showOffline() {
        offlineMode = true; catalog = Catalog(titles: downloads.items.map(\.title))
        if let owner = account?.id { history = WatchQueue.merged([], owner: owner) }
    }
    func reload() async {
        error = nil
        guard let owner = account?.id else { return }
        downloads.open(for: owner)
        do {
            let next = try await api.catalog()
            let saved = try await api.likes()
            guard account?.id == owner else { return }
            catalog = next; likes = saved; offlineMode = false
            await WatchQueue.flush(api: api, owner: owner)
            await refreshHistory()
            if let values = try? await api.viewerReminders(), account?.id == owner { reminders = values }
            if let values = try? await api.viewerNotificationPreferences(), account?.id == owner {
                notificationPreferences = values
                UserDefaults.standard.set(values["downloads"] ?? true, forKey: "oaflix.downloadNotifications.\(owner)")
            }
            await scheduleReminders()
        } catch let failure as URLError {
            guard account?.id == owner else { return }
            if [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(failure.code), !downloads.items.isEmpty { showOffline() }
            else { error = failure.localizedDescription }
        } catch { self.error = error.localizedDescription }
    }
    func refreshHistory() async {
        guard let owner = account?.id else { return }
        if !offlineMode { await WatchQueue.flush(api: api, owner: owner) }
        let remote = offlineMode ? history : ((try? await api.viewerHistory()) ?? history)
        guard account?.id == owner else { return }
        history = WatchQueue.merged(remote, owner: owner)
    }
    func toggle(_ id: String) async {
        guard !offlineMode else { return }
        do {
            let enabled = !likes.contains(id)
            try await api.setLike(id, enabled)
            if enabled { likes.insert(id) } else { likes.remove(id) }
        } catch { self.error = error.localizedDescription }
    }
    func toggleReminder(_ title: Title) async {
        guard !offlineMode, let owner = account?.id else { return }
        let enabled = !reminders.contains(title.id)
        do {
            try await api.setViewerReminder(title.id, enabled: enabled)
            guard owner == account?.id else { return }
            if enabled {
                reminders.insert(title.id)
                if notificationPreferences["new_releases"] ?? true, await ViewerAlerts.authorize() {
                    await ViewerAlerts.schedule(title, owner: owner)
                }
            } else {
                reminders.remove(title.id); ViewerAlerts.cancel(title.id, owner: owner)
            }
        } catch { self.error = error.localizedDescription }
    }
    func scheduleReminders() async {
        guard let owner = account?.id else { return }
        for title in catalog.titles where reminders.contains(title.id) {
            if notificationPreferences["new_releases"] ?? true { await ViewerAlerts.schedule(title, owner: owner) }
            else { ViewerAlerts.cancel(title.id, owner: owner) }
        }
    }
    func changeNotification(_ category: String, enabled: Bool) async {
        guard let owner = account?.id else { return }
        do {
            try await api.setViewerNotificationPreference(category, enabled: enabled)
            guard owner == account?.id else { return }
            notificationPreferences[category] = enabled
            if category == "downloads" { UserDefaults.standard.set(enabled, forKey: "oaflix.downloadNotifications.\(owner)") }
            if enabled { _ = await ViewerAlerts.authorize() }
            if category == "new_releases" { await scheduleReminders() }
        } catch { self.error = error.localizedDescription }
    }
    func signOut() async {
        if let owner = account?.id { await ViewerAlerts.clear(owner: owner) }
        downloads.open(for: nil); await api.signOut()
        account = nil; catalog = Catalog(); likes = []; error = nil; offlineMode = false
        history = []; reminders = []; notificationPreferences = [:]
    }
}
@main struct OAFLIXApp: App {
    @UIApplicationDelegateAdaptor(ViewerAppDelegate.self) private var appDelegate
    @StateObject private var store = ViewerStore()
    var body: some Scene {
        WindowGroup {
            ViewerLaunchRoot {
                if store.restoring { ZStack { ink.ignoresSafeArea(); ProgressView().tint(accent) } }
                else if store.account == nil { SignInView(store: store) }
                else { MainTabs(store: store).id(store.account?.id) }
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
    @State private var selected = "Home"
    @State private var query = ""
    @State private var homeEpoch=0
    @State private var discoverEpoch=0
    @State private var profileEpoch=0
    @StateObject private var guide:WalkthroughCoordinator
    init(store:ViewerStore) {
        self.store=store
        _guide=StateObject(wrappedValue:WalkthroughCoordinator(account:store.account?.id ?? "offline",role:"viewer",steps:ViewerWalkthrough.steps,skippable:true))
    }
    private var discovered: [Title] {
        store.catalog.titles.filter { t in t.kind != "episode" && (query.isEmpty || t.title.localizedCaseInsensitiveContains(query) || (t.genres ?? []).contains(where: { $0.localizedCaseInsensitiveContains(query) })) }
    }
    private func routeGuide() {
        guard !store.offlineMode,let id=guide.current?.id else {return}
        switch id {
        case "viewer.home-navigation","viewer.featured","viewer.continue-watching":
            selected="Home";homeEpoch+=1
        case "viewer.discover":
            query="";selected="Discover";discoverEpoch+=1
        case "viewer.details":
            selected="Discover"
        case "viewer.playback":
            // Keep the selected detail page, or restore Discover if a restart lost it.
            selected="Discover"
        case "viewer.downloads-reminders":
            if guide.progress.hasEvidence("downloads-opened") {selected="Home";homeEpoch+=1}
            else {selected="Profile";profileEpoch+=1}
        default: break
        }
    }
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        FirstRunGate(account: store.account?.id ?? "offline", role: "viewer", guide: guide,
                     enabled: !store.offlineMode, onFinish: {
                         selected = "Home"; query = ""; homeEpoch += 1; discoverEpoch += 1; profileEpoch += 1
                     }) {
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
            }.id(homeEpoch)
                .tabItem { Label("Home", systemImage: "house.fill") }.tag("Home")
            NavigationStack { TitleGrid(store: store, titles: store.catalog.titles.filter { $0.kind == "short_clip" && store.catalog.available($0) }, heading: "Shorts") }
                .tabItem { Label("Shorts", systemImage: "play.rectangle") }.tag("Shorts")
            NavigationStack {
                VStack(spacing:0) {
                    if guide.current?.id=="viewer.discover" && !store.offlineMode {
                        TextField("Search titles or genres",text:$query)
                            .textFieldStyle(.roundedBorder).padding()
                            .viewerSpotlight("viewer.discover",title:"Discover",instruction:"Type a movie title or genre and wait for matching catalogue results.")
                    }
                    TitleGrid(store:store,titles:discovered,heading:"Discover")
                }.searchable(text:$query,prompt:"Search titles or genres")
                    .onChange(of:query) { value in
                        if !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !discovered.isEmpty {
                            guide.record("search-returned",step:"viewer.discover")
                        }
                    }
            }.id(discoverEpoch).tabItem { Label("Discover", systemImage: "magnifyingglass") }.tag("Discover")
            NavigationStack { TitleGrid(store: store, titles: store.catalog.titles.filter { store.likes.contains($0.id) }, heading: "My List") }
                .tabItem { Label("My List", systemImage: "heart") }.tag("My List")
            NavigationStack { ViewerProfileView(store: store) }.id(profileEpoch)
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }.tag("Profile")
        }
        .environmentObject(guide)
        .safeAreaInset(edge:.top,spacing:0) {
            if guide.current != nil && !store.offlineMode {
                HStack {
                    Text("Walkthrough · \(guide.number) of \(guide.total)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Skip walkthrough") {guide.skip()}.font(.caption)
                }.padding(.horizontal).padding(.vertical,6).background(ink)
            }
        }
        .onAppear {routeGuide()}
        .onReceive(guide.$progress.map { "\($0.current?.id ?? "")|\($0.hasEvidence("downloads-opened"))" }.removeDuplicates()) { _ in
            DispatchQueue.main.async { routeGuide() }
        }
        .onChange(of: scenePhase) { phase in if phase == .active { Task { await store.reload() } } }
        .alert("OAFLIX", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("Retry") { Task { await store.reload() } }
            Button("Dismiss", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        }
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
    @EnvironmentObject private var guide:WalkthroughCoordinator
    let titles: [Title]
    let heading: String
    var body: some View {
        ScrollView {
            if titles.isEmpty { Text("No titles available").foregroundStyle(.secondary).padding(30) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 13)], alignment: .leading, spacing: 16) {
                ForEach(titles) { Movie in Tile(title: Movie, store: store) }
            }.padding()
                .viewerSpotlight("viewer.details",when:heading=="Discover" && !titles.isEmpty && !guide.complete,title:"Title details",instruction:"Tap a title to open its description and available playback options.")
                .viewerSpotlight("viewer.home-navigation",when:heading != "Discover" && guide.complete,title:"Browse genres",instruction:"The selected catalogue section is open.")
                .viewerSpotlight("viewer.playback",when:heading=="Discover" && !titles.isEmpty,title:"Choose a playable title",instruction:"Pick a playable movie to continue.")
        }.onAppear {
            if heading != "Discover" && !titles.isEmpty {guide.record("section-opened",step:"viewer.home-navigation")}
        }.background(ink).navigationTitle(heading).refreshable { await store.reload() }
    }
}
struct HomeView: View {
    @ObservedObject var store: ViewerStore
    @EnvironmentObject private var guide:WalkthroughCoordinator
    var mainTitles: [Title] { store.catalog.titles.filter { ["movie", "series"].contains($0.kind) && store.catalog.available($0) } }
    var hero: Title? { store.catalog.titles.first(where: { $0.is_featured == true && ["movie", "series"].contains($0.kind) }) ?? mainTitles.first }
    var genres: [String] {
        var seen = Set<String>()
        return mainTitles.flatMap { $0.genres ?? [] }.filter { seen.insert($0.lowercased()).inserted }.sorted()
    }
    var body: some View {
        ScrollViewReader {proxy in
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
                .viewerSpotlight("viewer.home-navigation",when:!genres.isEmpty && !guide.complete,title:"Browse a section",instruction:"Select one of these genres to open the catalogue.")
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
                    }.buttonStyle(.plain).id("viewer.featured")
                        .viewerSpotlight("viewer.featured",when:!guide.complete,title:"Featured title",instruction:"Tap the featured title to open its details.")
                }
                if store.offlineMode {
                    NavigationLink { DownloadsView(store: store, library: store.downloads) } label: {
                        Label("Offline mode — My Downloads", systemImage: "arrow.down.circle").padding().frame(maxWidth: .infinity).background(panel)
                    }
                }
                continueWatching.id("viewer.continue-watching")
                rail("Coming Soon", store.catalog.titles.filter { ["movie", "series"].contains($0.kind) && !store.catalog.available($0) }).id("viewer.downloads-reminders")
                rail("OAFLIX Shorts", store.catalog.titles.filter { $0.kind == "short_clip" && store.catalog.available($0) })
                rail("OAFLIX Animation", store.catalog.titles.filter { $0.kind == "animation" && store.catalog.available($0) })
                rail("Sermons", store.catalog.titles.filter { $0.kind == "sermon" && store.catalog.available($0) })
                rail("Courses", store.catalog.titles.filter { $0.kind == "course" && store.catalog.available($0) })
                rail("Recently Added", Array(mainTitles.prefix(12)))
                rail("My List", store.catalog.titles.filter { store.likes.contains($0.id) })
                if store.catalog.titles.isEmpty { Text("Your catalog will appear here. Pull down to refresh.").foregroundStyle(.secondary).padding() }
            }.padding(.vertical)
        }.onAppear { if let id=guide.current?.id { proxy.scrollTo(id,anchor:.center) } }
            .onChange(of:guide.current?.id){id in if let id {withAnimation{proxy.scrollTo(id,anchor:.center)}}}
        }.background(ink).refreshable { await store.reload() }
    }
    @ViewBuilder var continueWatching: some View {
        let entries = store.history.filter { $0.progress > 0 && $0.progress < 0.98 }
        let titles = entries.compactMap { entry in store.catalog.titles.first { $0.id == entry.id && (store.catalog.available($0) || store.downloads.ready($0.id) != nil) } }
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Continue Watching").font(.headline).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(titles.prefix(12)) { title in
                            VStack(alignment: .leading, spacing: 4) {
                                Tile(title: title, store: store)
                                ProgressView(value: entries.first(where: { $0.id == title.id })?.progress ?? 0).tint(accent)
                            }.frame(width: 112)
                        }
                    }.padding(.horizontal)
                }
            }.viewerSpotlight("viewer.continue-watching",when:!guide.complete,title:"Continue Watching",instruction:"Open a partially watched title and resume it.")
        }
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
            }.viewerSpotlight("viewer.downloads-reminders",when:name=="Coming Soon" && guide.progress.hasEvidence("downloads-opened"),title:"Release reminders",instruction:"Open an upcoming title to set a reminder.")
        }
    }
}
struct DetailView: View {
    @ObservedObject var store: ViewerStore
    @EnvironmentObject private var guide:WalkthroughCoordinator
    let title: Title
    @State private var playing: Title?
    @State private var trailer = false
    @State private var season = 1
    var children: [Title] { store.catalog.children(title) }
    var seasons: [Int] { Array(Set(children.filter { $0.kind == "episode" }.map { $0.season_number ?? 1 })).sorted() }
    var episodes: [Title] { children.filter { $0.kind != "episode" || ($0.season_number ?? 1) == season } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Poster(url: store.catalog.image(title, wide: true), wide: true)
                Text(title.displayName).font(.largeTitle.bold())
                    .viewerSpotlight("viewer.featured",when:guide.complete,title:"Featured title",instruction:"You opened the featured title.")
                    .viewerSpotlight("viewer.details",when:guide.complete,title:"Title details",instruction:"The title details have loaded.")
                Text(([title.content_rating].compactMap { $0 } + (title.genres ?? []) + (title.runtime_minutes.map { ["\($0) min"] } ?? [])).joined(separator: " · ")).foregroundStyle(.secondary)
                if let date = title.releaseDate { Text("Release: \(date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }
                if let warnings = title.content_warnings, !warnings.isEmpty {
                    Text("Content warnings: \(warnings.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                }
                if title.kind != "series", title.featurePath != nil, store.catalog.available(title) || store.downloads.ready(title.id) != nil {
                    Button { playing = title } label: { Label(store.history.contains(where: { $0.id == title.id && $0.progress > 0 }) ? "Resume" : "Play", systemImage: "play.fill").fontWeight(.bold).frame(maxWidth: .infinity).padding().background(accent, in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(.white) }
                        .viewerSpotlight("viewer.playback",when:playing==nil,title:"Play a movie",instruction:"Tap Play to start the movie and practise its controls.")
                        .viewerSpotlight("viewer.continue-watching",when:playing==nil && store.history.contains(where:{$0.id==title.id && $0.progress>0}),title:"Resume playback",instruction:"Tap Resume to continue where you stopped.")
                    if !store.offlineMode { DownloadControl(library: store.downloads, title: title, api: store.api) }
                }
                if let path = title.trailer_path, !path.isEmpty, !store.offlineMode {
                    Button { trailer = true } label: { Label("Watch trailer", systemImage: "play.rectangle").frame(maxWidth: .infinity).padding().background(panel, in: RoundedRectangle(cornerRadius: 10)) }
                }
                if !store.offlineMode {
                    GuidedFeature(id: "my-list", title: "Save a title", detail: "My List keeps titles you want to watch. Tap again to remove a saved title.", instruction: "Tap the highlighted My List button to change its saved status if you wish.", token: String(store.likes.contains(title.id))) {
                        Button { Task { await store.toggle(title.id) } } label: { Label(store.likes.contains(title.id) ? "In My List" : "My List", systemImage: store.likes.contains(title.id) ? "checkmark" : "plus").frame(maxWidth: .infinity).padding().background(panel, in: RoundedRectangle(cornerRadius: 10)) }
                    }
                }
                Text(title.synopsis ?? "").font(.body)
                if !store.catalog.available(title) && store.downloads.ready(title.id) == nil {
                    Text("Coming soon").foregroundStyle(accent)
                    if !store.offlineMode {
                        GuidedFeature(id: "release-reminder", title: "Release reminders", detail: "Save a reminder for an upcoming title. Tap again to remove it.", instruction: "Tap the highlighted reminder button if you want to change its status.", token: String(store.reminders.contains(title.id))) {
                            Button { Task {
                                let wasSet=store.reminders.contains(title.id)
                                await store.toggleReminder(title)
                                if !wasSet && store.reminders.contains(title.id) {guide.record("reminder-saved",step:"viewer.downloads-reminders")}
                            } } label: {
                                Label(store.reminders.contains(title.id) ? "Reminder set" : "Remind me", systemImage: store.reminders.contains(title.id) ? "bell.fill" : "bell").frame(maxWidth: .infinity).padding().background(panel, in: RoundedRectangle(cornerRadius: 10))
                            }.viewerSpotlight("viewer.downloads-reminders",when:guide.progress.hasEvidence("downloads-opened"),title:"Release reminder",instruction:"Tap Remind me to save a release reminder. If one is already saved, you may skip the walkthrough.")
                        }
                    }
                }
                if !children.isEmpty { Text(title.kind == "series" ? "Episodes" : "Parts").font(.headline) }
                if seasons.count > 1 {
                    Picker("Season", selection: $season) { ForEach(seasons, id: \.self) { Text("Season \($0)").tag($0) } }.pickerStyle(.menu)
                }
                ForEach(episodes) { episode in
                    VStack(alignment: .leading) {
                        Button { playing = episode } label: {
                            HStack {
                                Poster(url: store.catalog.image(episode, wide: true), wide: true).frame(width: 125)
                                VStack(alignment: .leading) { Text(episode.playbackLabel).font(.caption); Text(episode.displayName).bold() }
                                Spacer(); Image(systemName: "play.circle")
                            }.padding(.vertical, 6)
                        }.buttonStyle(.plain)
                            .viewerSpotlight("viewer.playback",when:playing==nil && episode.id==episodes.first?.id,title:"Start playback",instruction:"Tap the episode to start the real player.")
                        if episode.featurePath != nil && !store.offlineMode { DownloadControl(library: store.downloads, title: episode, api: store.api) }
                    }
                }
            }.padding()
        }.background(ink).navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let first=seasons.first { season=first }
                guide.record("featured-opened",step:"viewer.featured")
                guide.record("details-loaded",step:"viewer.details")
            }
            .fullScreenCover(item: $playing, onDismiss: { Task { await store.refreshHistory() } }) { selected in PlayerScreen(store: store, title: selected) }
            .fullScreenCover(isPresented: $trailer) { PlayerScreen(store: store, title: title, trailerPath: title.trailer_path) }
            .alert("Download", isPresented: Binding(get: { store.downloads.error != nil }, set: { if !$0 { store.downloads.error = nil } })) { Button("OK") { store.downloads.error = nil } } message: { Text(store.downloads.error ?? "") }
    }
}
