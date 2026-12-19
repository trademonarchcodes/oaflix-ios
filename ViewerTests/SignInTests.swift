import XCTest
import Foundation
@testable import OAFLIX

final class SignInTests: XCTestCase {
    func testHostedSimulatorKeepsAcceptedSessionInMemoryIfKeychainFails() async throws {
        let backend = Backend(transport: { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/auth/v1/token")
            XCTAssertEqual(request.url?.query, "grant_type=password")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNotNil(request.value(forHTTPHeaderField: "apikey"))
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
            XCTAssertEqual(body?["email"], "tester@example.invalid")
            XCTAssertEqual(body?["password"], " fixture-password ")
            let payload = #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600,"user":{"id":"fixture-id","email":"tester@example.invalid"}}"#
            return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, initialSession: nil, saveSession: { _ in throw BackendError.sessionStorage }, clearSession: {}, permitsMemoryOnlySession: true)
        let account = try await backend.signIn(email: " tester@example.invalid ", password: " fixture-password ")
        XCTAssertEqual(account.id, "fixture-id")
        let restored = try await backend.restore()
        XCTAssertEqual(restored?.id, account.id)
        await backend.signOut()
        let signedOut = try await backend.restore()
        XCTAssertNil(signedOut)
    }

    func testPhysicalDeviceRequiresSecureSessionStorage() async throws {
        let backend = Backend(transport: { request in
            let payload = #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600,"user":{"id":"fixture-id"}}"#
            return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, initialSession: nil, saveSession: { _ in throw BackendError.sessionStorage }, clearSession: {}, permitsMemoryOnlySession: false)
        do {
            _ = try await backend.signIn(email: "tester@example.invalid", password: "fixture-password")
            XCTFail("Expected secure storage failure")
        } catch BackendError.sessionStorage {}
        let restored = try await backend.restore()
        XCTAssertNil(restored)
    }

    func testInvalidCredentialsAreExplained() async throws {
        let backend = Backend(transport: { request in
            let payload = #"{"code":400,"error_code":"invalid_credentials","msg":"Invalid login credentials"}"#
            return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }, initialSession: nil, saveSession: { _ in XCTFail("Must not save rejected sign-in") }, clearSession: {}, permitsMemoryOnlySession: true)
        do {
            _ = try await backend.signIn(email: "tester@example.invalid", password: "bad-fixture")
            XCTFail("Expected rejection")
        } catch BackendError.authFailure(let message) {
            XCTAssertTrue(message.contains("Incorrect email or password"))
        }
    }
    func testUnverifiedEmailIsExplained() async throws {
        let backend = Backend(transport: { request in
            let payload = #"{"code":400,"error_code":"email_not_confirmed","msg":"Email not confirmed"}"#
            return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }, initialSession: nil, saveSession: { _ in XCTFail("Must not save rejected sign-in") }, clearSession: {})
        do {
            _ = try await backend.signIn(email: "tester@example.invalid", password: "fixture")
            XCTFail("Expected verification rejection")
        } catch BackendError.authFailure(let message) {
            XCTAssertTrue(message.contains("Verify your email"))
        }
    }

    func testExpiredSessionIsClearedOnlyOnDefinitiveRefreshRejection() async throws {
        let old = Session(access_token: "fixture-access", refresh_token: "fixture-refresh", expires_at: 1, expires_in: nil, user: Account(id: "fixture", email: nil))
        let backend = Backend(transport: { request in
            XCTAssertEqual(request.url?.query, "grant_type=refresh_token")
            let payload = #"{"code":400,"error_code":"refresh_token_not_found"}"#
            return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }, initialSession: old, saveSession: { _ in XCTFail("Must not save rejected refresh") }, clearSession: {})
        do {
            _ = try await backend.restore()
            XCTFail("Expected rejected refresh")
        } catch BackendError.rejectedRefresh {}
        let restored = try await backend.restore()
        XCTAssertNil(restored)
    }
}
