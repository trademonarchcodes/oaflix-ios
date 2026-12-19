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
        let fields = "id,title,synopsis,poster_url,poster_path,backdrop_url,backdrop_path,video_url,video_path,release_date,genres,content_type,is_featured,is_published,moderation_status,parent_content_id,season_number,episode_number,episode_title,intro_id,intro_start_seconds,intro_end_seconds,subtitle_tracks,audio_tracks,playback_sources,part_number,content_rating,content_warnings,runtime_minutes"
        let published: [Title] = try await request("/rest/v1/movies?select=\(fields)&is_published=eq.true&moderation_status=eq.approved&archived_at=is.null&order=created_at.desc", token: token)
        let featured: [Title] = try await request("/rest/v1/movies?select=id,title,synopsis,poster_url,poster_path,backdrop_url,backdrop_path,release_date,genres,content_type,is_featured,is_published,moderation_status,content_rating,runtime_minutes&is_featured=eq.true&content_type=in.(movie,series)&archived_at=is.null&order=created_at.desc", token: token)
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
