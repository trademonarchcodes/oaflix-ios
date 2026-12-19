import Foundation
import Security

struct Account: Codable { let id: String; let email: String? }
struct Session: Codable {
    let access_token: String
    let refresh_token: String
    let expires_at: Double?
    let expires_in: Double?
    let user: Account
    var expiry: Double { expires_at ?? 0 }
}
enum BackendError: LocalizedError {
    case response(Int), authFailure(String), rejectedRefresh, invalidSessionResponse, session, sessionStorage, media, invalidURL
    var errorDescription: String? {
        switch self {
        case .response(let code): return "OAFLIX connection failed (\(code)). Please retry."
        case .authFailure(let message): return message
        case .session, .rejectedRefresh: return "Your session expired. Please sign in again."
        case .invalidSessionResponse: return "OAFLIX received an invalid session response. Please retry."
        case .sessionStorage: return "Your session could not be saved securely. Please restart OAFLIX and try again."
        case .media: return "This video is not available right now."
        case .invalidURL: return "Invalid media link."
        }
    }
}
enum Vault {
    static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.devlyon.oaflix.ios", kSecAttrAccount as String: "viewer-session"]
    static func load() -> Session? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &value) == errSecSuccess, let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }
    static func save(_ value: Session) throws {
        let data = try JSONEncoder().encode(value)
        let update = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, update)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw BackendError.sessionStorage }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw BackendError.sessionStorage }
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}
enum SessionPolicy {
    static var permitsMemoryOnlySession: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
}

actor Backend {
    private let base = "https://ucmjkynbsuwvaqtfzrcq.supabase.co"
    private let key = "sb_publishable_M-YFR6WlHVbmPQiq6GY3Yg_-6ec8GOP"
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let saveSession: @Sendable (Session) throws -> Void
    private let clearSession: @Sendable () -> Void
    private let permitsMemoryOnlySession: Bool
    private var session: Session?
    init(
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) },
        initialSession: Session? = Vault.load(),
        saveSession: @escaping @Sendable (Session) throws -> Void = { try Vault.save($0) },
        clearSession: @escaping @Sendable () -> Void = { Vault.clear() },
        permitsMemoryOnlySession: Bool = SessionPolicy.permitsMemoryOnlySession
    ) {
        self.transport = transport
        self.session = initialSession
        self.saveSession = saveSession
        self.clearSession = clearSession
        self.permitsMemoryOnlySession = permitsMemoryOnlySession
    }
    private func accept(_ value: Session) throws {
        do { try saveSession(value) }
        catch {
            // Unsigned hosted simulators can lack Keychain entitlements. Retain
            // the authenticated session only in RAM, never in UserDefaults or files.
            guard permitsMemoryOnlySession else { throw BackendError.sessionStorage }
            clearSession()
        }
        session = value
    }
    private var refreshTask: Task<Session, Error>?
    private var generation = 0
    private struct AuthErrorPayload: Decodable {
        let code: String?
        private enum CodingKeys: String, CodingKey { case error_code, code }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Supabase can include a numeric legacy "code" alongside the string error_code.
            code = (try? values.decode(String.self, forKey: .error_code)) ??
                   (try? values.decode(String.self, forKey: .code))
        }
    }
    private struct Signed: Codable { let path: String?; let signedURL: String? }
    private struct Like: Codable { let movie_id: String }
    private struct Watch: Codable { let movie_id: String; let position_ms: Int; let duration_ms: Int }
    private func request<T: Decodable>(_ path: String, method: String = "GET", token: String? = nil,
        body: [String: Any]? = nil, prefer: String? = nil) async throws -> T {
        let data = try await raw(path, method: method, token: token, body: body, prefer: prefer)
        return try JSONDecoder().decode(T.self, from: data)
    }
    private func raw(_ path: String, method: String = "GET", token: String? = nil,
        body: [String: Any]? = nil, prefer: String? = nil) async throws -> Data {
        guard let url = URL(string: base + path) else { throw BackendError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        let (data, response) = try await transport(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if path.hasPrefix("/auth/v1/token") {
                let error = try? JSONDecoder().decode(AuthErrorPayload.self, from: data)
                if path.contains("grant_type=refresh_token"), let code = error?.code,
                   (400..<500).contains(status),
                   ["refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired", "user_not_found", "user_banned"].contains(code) {
                    throw BackendError.rejectedRefresh
                }
                switch error?.code {
                case "invalid_credentials": throw BackendError.authFailure("Incorrect email or password. Please try again.")
                case "email_not_confirmed": throw BackendError.authFailure("Verify your email address before signing in.")
                case "over_request_rate_limit", "over_email_send_rate_limit": throw BackendError.authFailure("Too many attempts. Wait a moment and try again.")
                case "captcha_failed": throw BackendError.authFailure("The security check could not be completed. Please try again.")
                default:
                    if status == 429 { throw BackendError.authFailure("Too many attempts. Wait a moment and try again.") }
                    if status == 400 && method == "POST" && path.contains("grant_type=password") {
                        throw BackendError.authFailure("Could not sign in. Check your email, password and email verification.")
                    }
                }
            }
            throw BackendError.response(status)
        }
        return data
    }
    private func normalized(_ session: Session) throws -> Session {
        guard !session.access_token.isEmpty, !session.refresh_token.isEmpty, !session.user.id.isEmpty else {
            throw BackendError.invalidSessionResponse
        }
        return Session(access_token: session.access_token, refresh_token: session.refresh_token,
                expires_at: session.expires_at ?? Date().timeIntervalSince1970 + (session.expires_in ?? 3600),
                expires_in: session.expires_in, user: session.user)
    }
    func signIn(email: String, password: String) async throws -> Account {
        generation += 1
        refreshTask?.cancel(); refreshTask = nil
        let current = generation
        let result: Session
        do {
            result = try await request("/auth/v1/token?grant_type=password", method: "POST", body: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password])
        } catch is DecodingError { throw BackendError.invalidSessionResponse }
        guard current == generation else { throw CancellationError() }
        let value = try normalized(result)
        try accept(value)
        return value.user
    }
    func cachedOfflineAccount() -> Account? { session?.user }
    func restore() async throws -> Account? {
        guard session != nil else { return nil }
        return try await valid().user
    }
    func signOut() {
        generation += 1; refreshTask?.cancel(); refreshTask = nil; session = nil; clearSession()
    }
    private func valid() async throws -> Session {
        guard let session else { throw BackendError.session }
        if session.expiry > Date().timeIntervalSince1970 + 60 { return session }
        if let refreshTask { return try await refreshTask.value }
        let current = generation
        let task = Task { () throws -> Session in
            do {
                let value: Session = try await self.request("/auth/v1/token?grant_type=refresh_token", method: "POST", body: ["refresh_token": session.refresh_token])
                guard current == self.generation else { throw CancellationError() }
                let refreshed = try self.normalized(value)
                try self.accept(refreshed)
                return refreshed
            } catch BackendError.rejectedRefresh {
                if current == self.generation {
                    self.session = nil
                    self.clearSession()
                }
                throw BackendError.rejectedRefresh
            }
        }
        refreshTask = task
        defer { if generation == current { refreshTask = nil } }
        return try await task.value
    }
    private func resolved(_ raw: String) -> URL? {
        if let url = URL(string: raw), url.scheme == "https" { return url }
        return URL(string: base + "/storage/v1/" + raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }
    func media(_ path: String) async throws -> URL {
        if let url = URL(string: path), url.scheme == "https" { return url }
        let auth = try await valid()
        let urls = try await sign([path], token: auth.access_token)
        guard let url = urls[path] else { throw BackendError.media }
        return url
    }
    private func sign(_ paths: [String], token: String) async throws -> [String: URL] {
        let unique = Array(Set(paths.filter { !$0.isEmpty })).sorted()
        var result: [String: URL] = [:]
        for start in stride(from: 0, to: unique.count, by: 80) {
            let group = Array(unique[start..<min(start + 80, unique.count)])
            let rows: [Signed] = try await request("/storage/v1/object/sign/oaflix-media", method: "POST", token: token, body: ["paths": group, "expiresIn": 21600])
            for row in rows { if let path = row.path, let raw = row.signedURL, let url = resolved(raw) { result[path] = url } }
        }
        return result
    }
    func catalog() async throws -> Catalog {
        let token = try await valid().access_token
        let fields = "id,title,synopsis,poster_url,poster_path,backdrop_url,backdrop_path,video_url,video_path,release_date,genres,content_type,is_featured,is_published,moderation_status,parent_content_id,season_number,episode_number,episode_title,intro_id,intro_start_seconds,intro_end_seconds,subtitle_tracks,audio_tracks,playback_sources,part_number,content_rating,content_warnings,runtime_minutes,trailer_path"
        let published: [Title] = try await request("/rest/v1/movies?select=\(fields)&is_published=eq.true&moderation_status=eq.approved&archived_at=is.null&order=created_at.desc", token: token)
        let featured: [Title] = try await request("/rest/v1/movies?select=id,title,synopsis,poster_url,poster_path,backdrop_url,backdrop_path,release_date,genres,content_type,is_featured,is_published,moderation_status,content_rating,runtime_minutes,trailer_path&is_featured=eq.true&content_type=in.(movie,series)&archived_at=is.null&order=created_at.desc", token: token)
        var seen = Set<String>()
        let titles = (published + featured).filter { seen.insert($0.id).inserted }
        let intros: [Intro] = try await request("/rest/v1/video_intros?select=id,intro_kind,storage_path,is_default&is_active=eq.true&order=created_at.desc", token: token)
        let artwork = try await sign(titles.flatMap { [$0.poster_path, $0.backdrop_path].compactMap { $0 } }, token: token)
        return Catalog(titles: titles, artwork: artwork, intros: intros)
    }
    func likes() async throws -> Set<String> {
        let auth = try await valid()
        let rows: [Like] = try await request("/rest/v1/movie_likes?select=movie_id&user_id=eq.\(auth.user.id)", token: auth.access_token)
        return Set(rows.map(\.movie_id))
    }
    func setLike(_ id: String, _ enabled: Bool) async throws {
        let auth = try await valid()
        if enabled {
            _ = try await raw("/rest/v1/movie_likes?on_conflict=movie_id,user_id", method: "POST", token: auth.access_token, body: ["movie_id": id, "user_id": auth.user.id], prefer: "resolution=ignore-duplicates,return=minimal")
        } else {
            _ = try await raw("/rest/v1/movie_likes?movie_id=eq.\(id)&user_id=eq.\(auth.user.id)", method: "DELETE", token: auth.access_token)
        }
    }
    func watchPosition(_ id: String) async throws -> Double? {
        let auth = try await valid()
        let rows: [Watch] = try await request("/rest/v1/watch_progress?select=movie_id,position_ms,duration_ms&user_id=eq.\(auth.user.id)&movie_id=eq.\(id)", token: auth.access_token)
        return rows.first.flatMap { $0.position_ms > 0 && $0.position_ms < $0.duration_ms ? Double($0.position_ms)/1000 : nil }
    }
    func saveFeature(_ id: String, accountID: String, position: Double, duration: Double, completed: Bool = false) async throws {
        let auth = try await valid()
        guard auth.user.id == accountID else { return }
        if completed {
            _ = try await raw("/rest/v1/watch_progress?movie_id=eq.\(id)&user_id=eq.\(auth.user.id)", method: "DELETE", token: auth.access_token)
        } else {
            guard position.isFinite, duration.isFinite, position >= 0, duration > 0 else { return }
            _ = try await raw("/rest/v1/watch_progress?on_conflict=user_id,movie_id", method: "POST", token: auth.access_token, body: ["movie_id": id, "user_id": auth.user.id, "position_ms": Int(position*1000), "duration_ms": Int(duration*1000), "updated_at": ISO8601DateFormatter().string(from: Date())], prefer: "resolution=merge-duplicates,return=minimal")
        }
    }
}


struct ViewerProfile: Codable, Equatable {
    let id: String
    let email: String?
    let createdAt: String?
    var displayName: String
    var avatarURL: String?
    var name: String { displayName.isEmpty ? "OAFLIX Viewer" : displayName }
}
struct ViewerHistory: Identifiable, Equatable {
    let id: String
    let lastWatched: String?
    let positionMS: Int
    let durationMS: Int
    var progress: Double {
        guard durationMS > 0 else { return 0 }
        return min(max(Double(positionMS) / Double(durationMS), 0), 1)
    }
}
struct CreatorRequest {
    var name = ""
    var whatsapp = ""
    var phone = ""
    var email = ""
    var introduction = ""
    var kind = "both"
    var portfolio = ""
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        [whatsapp, phone, email].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

extension Backend {
    private struct ProfileUser: Decodable { let id: String; let email: String?; let created_at: String? }
    private struct ProfileRow: Decodable { let display_name: String?; let avatar_url: String? }
    private struct ViewRow: Decodable { let movie_id: String; let created_at: String? }
    private struct ProgressRow: Decodable {
        let movie_id: String
        let position_ms: Int
        let duration_ms: Int
        let updated_at: String?
    }
    func viewerProfile() async throws -> ViewerProfile {
        let auth = try await valid()
        let user: ProfileUser = try await request("/auth/v1/user", token: auth.access_token)
        guard user.id == auth.user.id else { throw BackendError.session }
        let rows: [ProfileRow] = try await request("/rest/v1/profiles?select=display_name,avatar_url&user_id=eq.\(auth.user.id)", token: auth.access_token)
        guard session?.user.id == auth.user.id else { throw CancellationError() }
        return ViewerProfile(id: auth.user.id, email: user.email, createdAt: user.created_at,
                             displayName: rows.first?.display_name ?? "", avatarURL: rows.first?.avatar_url)
    }
    func saveViewerProfile(name rawName: String, jpeg: Data?) async throws -> ViewerProfile {
        let auth = try await valid()
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else {
            throw BackendError.authFailure("Enter a display name of 1–100 characters.")
        }
        var body: [String: Any] = ["user_id": auth.user.id, "display_name": name]
        if let jpeg {
            guard !jpeg.isEmpty, jpeg.count <= 4 * 1024 * 1024, UUID(uuidString: auth.user.id) != nil else {
                throw BackendError.authFailure("Choose a smaller profile photo.")
            }
            let path = auth.user.id + "/" + UUID().uuidString.lowercased() + ".jpg"
            guard let url = URL(string: base + "/storage/v1/object/profile-avatars/" + path) else { throw BackendError.invalidURL }
            var upload = URLRequest(url: url, timeoutInterval: 60)
            upload.httpMethod = "POST"
            upload.setValue(key, forHTTPHeaderField: "apikey")
            upload.setValue("Bearer " + auth.access_token, forHTTPHeaderField: "Authorization")
            upload.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            upload.setValue("3600", forHTTPHeaderField: "Cache-Control")
            upload.setValue("false", forHTTPHeaderField: "x-upsert")
            upload.httpBody = jpeg
            let (_, response) = try await transport(upload)
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                throw BackendError.authFailure("Could not upload your profile photo. Please retry.")
            }
            body["avatar_url"] = base + "/storage/v1/object/public/profile-avatars/" + path
        }
        guard session?.user.id == auth.user.id else { throw CancellationError() }
        _ = try await raw("/rest/v1/profiles?on_conflict=user_id", method: "POST", token: auth.access_token,
                          body: body, prefer: "resolution=merge-duplicates,return=minimal")
        guard session?.user.id == auth.user.id else { throw CancellationError() }
        return try await viewerProfile()
    }
    private func confirmCurrentPassword(_ password: String) async throws -> Session {
        let old = try await valid()
        guard !password.isEmpty, let email = old.user.email, !email.isEmpty else {
            throw BackendError.authFailure("Enter your current password.")
        }
        generation += 1
        refreshTask?.cancel(); refreshTask = nil
        let current = generation
        let value: Session = try await request("/auth/v1/token?grant_type=password", method: "POST", body: ["email": email, "password": password])
        guard generation == current, session?.user.id == old.user.id, value.user.id == old.user.id else {
            throw BackendError.session
        }
        let checked = try normalized(value)
        try accept(checked)
        return checked
    }
    func updateViewerEmail(currentPassword: String, email: String) async throws {
        let newEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard newEmail.contains("@"), !newEmail.isEmpty else { throw BackendError.authFailure("Enter a valid email address.") }
        let auth = try await confirmCurrentPassword(currentPassword)
        guard newEmail.caseInsensitiveCompare(auth.user.email ?? "") != .orderedSame else {
            throw BackendError.authFailure("Enter a different email address.")
        }
        _ = try await raw("/auth/v1/user", method: "PUT", token: auth.access_token, body: ["email": newEmail])
    }
    func updateViewerPassword(currentPassword: String, newPassword: String) async throws {
        guard newPassword.count >= 8 else { throw BackendError.authFailure("Use at least 8 characters for the new password.") }
        let auth = try await confirmCurrentPassword(currentPassword)
        _ = try await raw("/auth/v1/user", method: "PUT", token: auth.access_token, body: ["password": newPassword])
    }
    func deleteViewerAccount(currentPassword: String) async throws {
        let auth = try await confirmCurrentPassword(currentPassword)
        _ = try await raw("/functions/v1/delete-account", method: "POST", token: auth.access_token, body: [:])
        clearLocalViewerHistory(accountID: auth.user.id)
        if session?.user.id == auth.user.id { signOut() }
    }
    func recordViewerView(_ movieID: String, accountID: String) async throws {
        let auth = try await valid()
        guard auth.user.id == accountID else { return }
        _ = try await raw("/rest/v1/movie_views", method: "POST", token: auth.access_token,
                          body: ["user_id": auth.user.id, "movie_id": movieID], prefer: "return=minimal")
    }
    func viewerHistory() async throws -> [ViewerHistory] {
        let auth = try await valid()
        let views: [ViewRow] = try await request("/rest/v1/movie_views?select=movie_id,created_at&user_id=eq.\(auth.user.id)&order=created_at.desc&limit=1000", token: auth.access_token)
        let progress: [ProgressRow] = try await request("/rest/v1/watch_progress?select=movie_id,position_ms,duration_ms,updated_at&user_id=eq.\(auth.user.id)&order=updated_at.desc", token: auth.access_token)
        guard session?.user.id == auth.user.id else { throw CancellationError() }
        var byID: [String: ViewerHistory] = [:]
        for view in views where byID[view.movie_id] == nil {
            byID[view.movie_id] = ViewerHistory(id: view.movie_id, lastWatched: view.created_at, positionMS: 0, durationMS: 0)
        }
        for row in progress {
            let date = max(byID[row.movie_id]?.lastWatched ?? "", row.updated_at ?? "")
            byID[row.movie_id] = ViewerHistory(id: row.movie_id, lastWatched: date.isEmpty ? nil : date,
                                              positionMS: row.position_ms, durationMS: row.duration_ms)
        }
        return byID.values.sorted { ($0.lastWatched ?? "") > ($1.lastWatched ?? "") }
    }
    private func clearLocalViewerHistory(accountID: String, movieID: String? = nil) {
        let prefix = "oaflix.resume.\(accountID)."
        if let movieID { UserDefaults.standard.removeObject(forKey: prefix + movieID) }
        else {
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
    func removeViewerHistory(movieID: String? = nil) async throws {
        let auth = try await valid()
        let userFilter = "user_id=eq.\(auth.user.id)"
        let filter = userFilter + (movieID.map { "&movie_id=eq.\($0)" } ?? "")
        _ = try await raw("/rest/v1/movie_views?" + filter, method: "DELETE", token: auth.access_token)
        _ = try await raw("/rest/v1/watch_progress?" + filter, method: "DELETE", token: auth.access_token)
        clearLocalViewerHistory(accountID: auth.user.id, movieID: movieID)
    }
    func sendViewerFeedback(category: String, subject: String, message: String) async throws {
        let auth = try await valid()
        let cleanSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["general", "suggestion", "problem", "playback", "account"].contains(category),
              !cleanSubject.isEmpty, !cleanMessage.isEmpty else { throw BackendError.authFailure("Enter a subject and your feedback.") }
        _ = try await raw("/rest/v1/viewer_feedback", method: "POST", token: auth.access_token,
                          body: ["user_id": auth.user.id, "category": category, "subject": cleanSubject, "message": cleanMessage], prefer: "return=minimal")
    }
    func submitCreatorRequest(_ form: CreatorRequest) async throws {
        let auth = try await valid()
        guard form.valid, ["movies", "videos", "both"].contains(form.kind) else {
            throw BackendError.authFailure("Enter your name and at least one contact method.")
        }
        func optional(_ value: String) -> Any {
            let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty { return NSNull() }
            return cleaned
        }
        let body: [String: Any] = ["user_id": auth.user.id, "applicant_name": form.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                  "whatsapp_number": optional(form.whatsapp), "phone_number": optional(form.phone),
                                  "email": optional(form.email), "introduction": optional(form.introduction),
                                  "creator_type": form.kind, "portfolio_url": optional(form.portfolio)]
        _ = try await raw("/rest/v1/creator_applications", method: "POST", token: auth.access_token, body: body, prefer: "return=minimal")
    }
}

extension Backend {
    struct ReminderRow: Decodable { let movie_id: String }
    struct PreferenceRow: Decodable { let category: String; let enabled: Bool }
    func viewerReminders() async throws -> Set<String> {
        let auth = try await valid()
        let rows: [ReminderRow] = try await request("/rest/v1/movie_reminders?select=movie_id&user_id=eq.\(auth.user.id)", token: auth.access_token)
        return Set(rows.map(\.movie_id))
    }
    func setViewerReminder(_ id: String, enabled: Bool) async throws {
        let auth = try await valid()
        if enabled {
            _ = try await raw("/rest/v1/movie_reminders?on_conflict=user_id,movie_id", method: "POST", token: auth.access_token, body: ["user_id":auth.user.id,"movie_id":id], prefer: "resolution=ignore-duplicates,return=minimal")
        } else {
            _ = try await raw("/rest/v1/movie_reminders?user_id=eq.\(auth.user.id)&movie_id=eq.\(id)", method: "DELETE", token: auth.access_token)
        }
    }
    func viewerNotificationPreferences() async throws -> [String: Bool] {
        let auth = try await valid()
        let rows: [PreferenceRow] = try await request("/rest/v1/push_notification_preferences?select=category,enabled&user_id=eq.\(auth.user.id)&app_id=eq.viewer", token: auth.access_token)
        return rows.reduce(into: [:]) { $0[$1.category] = $1.enabled }
    }
    func setViewerNotificationPreference(_ category: String, enabled: Bool) async throws {
        guard ["new_releases","account","downloads"].contains(category) else { return }
        let auth = try await valid()
        _ = try await raw("/rest/v1/push_notification_preferences?on_conflict=user_id,app_id,category", method: "POST", token: auth.access_token, body: ["user_id":auth.user.id,"app_id":"viewer","category":category,"enabled":enabled], prefer: "resolution=merge-duplicates,return=minimal")
    }
}
