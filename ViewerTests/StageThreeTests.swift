import XCTest
import Foundation
@testable import OAFLIX

final class StageThreeTests: XCTestCase {
    func testOfflineAuthorizationExpiresAndIsAccountScoped() throws {
        let title = try JSONDecoder().decode(Title.self, from: Data(#"{"id":"m","title":"Movie"}"#.utf8))
        let now = Date()
        let item = OfflineTitle(title: title, owner: "account-a", folder: "folder", created: now, expires: now.addingTimeInterval(100), bytes: 500, feature: "video.mp4", captions: ["captions":"caption.vtt"])
        XCTAssertTrue(item.valid(for: "account-a", at: now))
        XCTAssertFalse(item.valid(for: "account-b", at: now))
        XCTAssertFalse(item.valid(for: "account-a", at: now.addingTimeInterval(100)))
        let decoded = try JSONDecoder().decode(OfflineTitle.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded.title.id, title.id)
        XCTAssertEqual(decoded.captions["captions"], "caption.vtt")
    }
    @MainActor func testLocalWatchQueueIsScopedAndCompletionRemovesContinueWatching() async {
        let owner = UUID().uuidString, other = UUID().uuidString
        defer { WatchQueue.write([], owner: owner); WatchQueue.write([], owner: other) }
        let watch = PendingWatch(id: "movie-a", position: 20, duration: 100, completed: false, date: Date())
        WatchQueue.put(watch, owner: owner)
        XCTAssertEqual(WatchQueue.merged([], owner: owner).first?.progress, 0.2)
        XCTAssertTrue(WatchQueue.read(other).isEmpty)
        let completed = PendingWatch(id: watch.id, position: 0, duration: 100, completed: true, date: Date())
        WatchQueue.put(completed, owner: owner)
        WatchQueue.remove(watch, owner: owner)
        XCTAssertEqual(WatchQueue.read(owner), [completed])
        XCTAssertTrue(WatchQueue.merged([], owner: owner).isEmpty)
    }
    func testTrailerAndReleaseDateDecodeAndPartsAreOrdered() throws {
        let entries = try JSONDecoder().decode([Title].self, from: Data("""
        [{"id":"parent","title":"Movie","trailer_path":"trailers/movie.mp4","release_date":"2025-05-01","is_published":true,"moderation_status":"approved"},
         {"id":"2","parent_content_id":"parent","title":"Part two","part_number":2,"content_type":"movie_part","is_published":true,"moderation_status":"approved"},
         {"id":"1","parent_content_id":"parent","title":"Part one","part_number":1,"content_type":"movie_part","is_published":true,"moderation_status":"approved"}]
        """.utf8))
        XCTAssertEqual(entries[0].trailer_path, "trailers/movie.mp4")
        XCTAssertNotNil(entries[0].releaseDate)
        XCTAssertTrue(entries[0].released)
        let catalog = Catalog(titles: entries)
        XCTAssertEqual(catalog.children(entries[0]).map(\.id), ["1","2"])
    }
    func testReminderAndPreferenceRequestsUseAuthenticatedAccount() async throws {
        let owner = "11111111-1111-4111-8111-111111111111"
        let movie = "22222222-2222-4222-8222-222222222222"
        let session = Session(access_token: "fixture-token", refresh_token: "fixture-refresh", expires_at: Date().timeIntervalSince1970 + 3600, expires_in: 3600, user: Account(id: owner, email: nil))
        let backend = Backend(transport: { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
            let path = request.url!.path
            let method = request.httpMethod
            let result: String
            if method == "GET" {
                XCTAssertTrue(request.url?.query?.contains("user_id=eq.\(owner)") == true)
                result = path.contains("movie_reminders") ? "[{\"movie_id\":\"\(movie)\"}]" : #"[{"category":"downloads","enabled":false}]"#
            } else if method == "POST" {
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
                XCTAssertEqual(body?["user_id"] as? String, owner)
                if path.contains("movie_reminders") { XCTAssertEqual(body?["movie_id"] as? String, movie) }
                else { XCTAssertEqual(body?["app_id"] as? String, "viewer"); XCTAssertEqual(body?["enabled"] as? Bool, false) }
                result = ""
            } else {
                XCTAssertTrue(request.url?.query?.contains("user_id=eq.\(owner)") == true)
                XCTAssertTrue(request.url?.query?.contains("movie_id=eq.\(movie)") == true)
                result = ""
            }
            return (Data(result.utf8), HTTPURLResponse(url: request.url!, statusCode: method == "GET" ? 200 : 204, httpVersion: nil, headerFields: nil)!)
        }, initialSession: session, saveSession: { _ in }, clearSession: {})
        let reminders = try await backend.viewerReminders()
        XCTAssertEqual(reminders, Set([movie]))
        try await backend.setViewerReminder(movie, enabled: true)
        try await backend.setViewerReminder(movie, enabled: false)
        let prefs = try await backend.viewerNotificationPreferences()
        XCTAssertEqual(prefs["downloads"], false)
        try await backend.setViewerNotificationPreference("downloads", enabled: false)
    }
}
