import Foundation
import XCTest
@testable import OAFLIX

final class ProfileTests: XCTestCase {
    private static let userID = "11111111-1111-4111-8111-111111111111"
    private static let movieID = "22222222-2222-4222-8222-222222222222"
    private func existingSession() -> Session {
        Session(access_token: "fixture-user-token", refresh_token: "fixture-refresh", expires_at: Date().timeIntervalSince1970 + 3600,
                expires_in: 3600, user: Account(id: Self.userID, email: "viewer@example.invalid"))
    }
    private static func response(_ request: URLRequest, _ code: Int, _ data: String = "") -> (Data, URLResponse) {
        (Data(data.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
    func testProfileReadsAndWritesOnlyCurrentAccount() async throws {
        let backend = Backend(transport: { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-user-token")
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/rest/v1/profiles"):
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
                XCTAssertEqual(body?["user_id"], Self.userID)
                XCTAssertEqual(body?["display_name"], "Viewer Name")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Prefer"), "resolution=merge-duplicates,return=minimal")
                return Self.response(request, 201)
            case ("GET", "/auth/v1/user"):
                return Self.response(request, 200, "{\"id\":\"\(Self.userID)\",\"email\":\"viewer@example.invalid\",\"created_at\":\"2026-12-01T12:00:00Z\"}")
            case ("GET", "/rest/v1/profiles"):
                XCTAssertTrue(request.url?.query?.contains("user_id=eq.\(Self.userID)") == true)
                return Self.response(request, 200, #"[{"display_name":"Viewer Name","avatar_url":null}]"#)
            default:
                XCTFail("Unexpected profile request")
                return Self.response(request, 400)
            }
        }, initialSession: existingSession(), saveSession: { _ in }, clearSession: {})
        let profile = try await backend.saveViewerProfile(name: "  Viewer Name  ", jpeg: nil)
        XCTAssertEqual(profile.displayName, "Viewer Name")
        XCTAssertEqual(profile.email, "viewer@example.invalid")
        XCTAssertEqual(profile.id, Self.userID)
    }
    func testHistoryMergesViewsWithPreviouslySavedProgress() async throws {
        let backend = Backend(transport: { request in
            XCTAssertTrue(request.url?.query?.contains("user_id=eq.\(Self.userID)") == true)
            if request.url?.path == "/rest/v1/movie_views" {
                return Self.response(request, 200, "[{\"movie_id\":\"\(Self.movieID)\",\"created_at\":\"2026-12-15T12:00:00Z\"},{\"movie_id\":\"\(Self.movieID)\",\"created_at\":\"2026-12-14T12:00:00Z\"}]")
            }
            XCTAssertEqual(request.url?.path, "/rest/v1/watch_progress")
            return Self.response(request, 200, "[{\"movie_id\":\"\(Self.movieID)\",\"position_ms\":5000,\"duration_ms\":10000,\"updated_at\":\"2026-12-16T12:00:00Z\"}]")
        }, initialSession: existingSession(), saveSession: { _ in }, clearSession: {})
        let history = try await backend.viewerHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.progress, 0.5)
        XCTAssertEqual(history.first?.lastWatched, "2026-12-16T12:00:00Z")
    }
    func testFeedbackAndCreatorApplicationAreScopedAndValidated() async throws {
        let backend = Backend(transport: { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            XCTAssertEqual(body?["user_id"] as? String, Self.userID)
            if request.url?.path == "/rest/v1/viewer_feedback" {
                XCTAssertEqual(body?["category"] as? String, "playback")
                XCTAssertEqual(body?["subject"] as? String, "Subject")
            } else {
                XCTAssertEqual(request.url?.path, "/rest/v1/creator_applications")
                XCTAssertEqual(body?["applicant_name"] as? String, "Creator")
                XCTAssertEqual(body?["creator_type"] as? String, "videos")
                XCTAssertTrue(body?["phone_number"] is NSNull)
            }
            return Self.response(request, 201)
        }, initialSession: existingSession(), saveSession: { _ in }, clearSession: {})
        try await backend.sendViewerFeedback(category: "playback", subject: " Subject ", message: "Fixture feedback")
        var creator = CreatorRequest()
        XCTAssertFalse(creator.valid)
        creator.name = "Creator"; creator.email = "creator@example.invalid"; creator.kind = "videos"
        XCTAssertTrue(creator.valid)
        try await backend.submitCreatorRequest(creator)
    }
    func testPasswordChangeUsesReauthenticatedToken() async throws {
        let backend = Backend(transport: { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
            if request.url?.path == "/auth/v1/token" {
                XCTAssertEqual(body?["email"], "viewer@example.invalid")
                XCTAssertEqual(body?["password"], "fixture-current")
                return Self.response(request, 200, "{\"access_token\":\"fixture-new-token\",\"refresh_token\":\"fixture-refresh-2\",\"expires_in\":3600,\"user\":{\"id\":\"\(Self.userID)\",\"email\":\"viewer@example.invalid\"}}")
            }
            XCTAssertEqual(request.url?.path, "/auth/v1/user")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-new-token")
            XCTAssertEqual(body?["password"], "fixture-new-password")
            return Self.response(request, 200, "{}")
        }, initialSession: existingSession(), saveSession: { _ in }, clearSession: {})
        try await backend.updateViewerPassword(currentPassword: "fixture-current", newPassword: "fixture-new-password")
    }
    func testRejectedReauthenticationPreventsAccountDeletion() async throws {
        let backend = Backend(transport: { request in
            XCTAssertEqual(request.url?.path, "/auth/v1/token")
            return Self.response(request, 400, #"{"code":400,"error_code":"invalid_credentials"}"#)
        }, initialSession: existingSession(), saveSession: { _ in XCTFail("Rejected sign-in must not save a session") }, clearSession: {})
        do {
            try await backend.deleteViewerAccount(currentPassword: "incorrect-fixture")
            XCTFail("Rejected current password must prevent deletion")
        } catch BackendError.authFailure {}
    }
}
