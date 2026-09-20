import XCTest
@testable import FreeTube

final class InnerTubeHTTPTests: XCTestCase {
    func test401DoesNotExpireCookies() {
        XCTAssertNil(InnerTubeHTTP.sessionError(statusCode: 401, body: Data()))
    }

    func test403DoesNotExpireCookies() {
        let unauthenticated = Data(#"{"error":{"status":"UNAUTHENTICATED"}}"#.utf8)
        let generic = Data(#"{"error":{"code":403,"message":"The request cannot be completed"}}"#.utf8)
        XCTAssertNil(InnerTubeHTTP.sessionError(statusCode: 403, body: unauthenticated))
        XCTAssertNil(InnerTubeHTTP.sessionError(statusCode: 403, body: generic))
    }

    func testLOGIN_REQUIREDDoesNotExpireCookies() {
        let bot = Data(#"{"error":{"status":"LOGIN_REQUIRED","message":"Sign in to confirm you're not a bot"}}"#.utf8)
        let player = Data(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED"}}"#.utf8)
        XCTAssertNil(InnerTubeHTTP.sessionError(statusCode: 403, body: bot))
        XCTAssertNil(InnerTubeHTTP.sessionError(statusCode: 200, body: player))
    }
}
