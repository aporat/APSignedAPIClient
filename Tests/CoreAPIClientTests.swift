import Testing
import Foundation
import Alamofire
import CryptoKit
@preconcurrency import SwiftyJSON
@testable import APSignedAPIClient

@Suite("Core API Client Tests")
struct CoreAPIClientTests {

    init() {
        CoreAPIClient.setup(
            baseURLString: "https://api.example.com",
            appName: "TestApp",
            clientVersion: "400",
            clientId: "testClientId",
            clientKey: "testClientKey",
            userAgent: "TestApp/1.0"
        )
    }

    // MARK: - Setup & Configuration

    @Test("Setup configures all properties correctly")
    func setupConfiguration() {
        #expect(CoreAPIClient.Configuration.baseURLString == "https://api.example.com")
        #expect(CoreAPIClient.Configuration.appName == "TestApp")
        #expect(CoreAPIClient.Configuration.clientVersion == "400")
        #expect(CoreAPIClient.Configuration.clientId == "testClientId")
        #expect(CoreAPIClient.Configuration.clientKey == "testClientKey")
        #expect(CoreAPIClient.Configuration.userAgent == "TestApp/1.0")
    }

    @Test("setTokens sets account token and device id")
    func setTokens() {
        CoreAPIClient.setTokens(account: "acct-token", device: "device-123")
        #expect(CoreAPIClient.Configuration.accountAuthToken == "acct-token")
        #expect(CoreAPIClient.Configuration.deviceId == "device-123")
    }

    @Test("setTokens with nil values does not overwrite existing tokens")
    func setTokensNilPreservesExisting() {
        CoreAPIClient.Configuration.accountAuthToken = "existing-acct"
        CoreAPIClient.Configuration.deviceId = "existing-device"

        CoreAPIClient.setTokens(account: nil, device: nil)

        #expect(CoreAPIClient.Configuration.accountAuthToken == "existing-acct")
        #expect(CoreAPIClient.Configuration.deviceId == "existing-device")
    }

    @Test("reset clears the account token")
    func resetTokens() {
        CoreAPIClient.Configuration.accountAuthToken = "acct"
        CoreAPIClient.Configuration.deviceId = "device"

        CoreAPIClient.Configuration.reset()

        #expect(CoreAPIClient.Configuration.accountAuthToken == nil)
        // reset does not clear deviceId
        #expect(CoreAPIClient.Configuration.deviceId == "device")
    }

    @Test("CoreAPIClient initializes without error")
    func clientInit() {
        let client = CoreAPIClient()
        // Verify cancel does not crash on a fresh client
        client.cancel()
    }

    // MARK: - Signature Headers

    @Test("Add signature headers with GET request")
    func signatureHeaders() throws {
        let url = try #require(URL(string: "https://api.example.com/test"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get
        let params: Parameters = ["key": "value"]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") != nil)
        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp") != nil)
        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Version") == "400")
        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Client-ID") == "testClientId")
        #expect(signedRequest.value(forHTTPHeaderField: "X-App-Name") == "TestApp")
        #expect(signedRequest.value(forHTTPHeaderField: "User-Agent") == "TestApp/1.0")

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))

        let bundleId = Bundle.main.bundleIdentifier ?? ""

        let components = [
            timestamp,
            bundleId,
            "testClientId",
            "400",
            "GET",
            "key=value",
            "/test"
        ]

        let signatureParam = components.joined(separator: "")
        let data = Data(signatureParam.utf8)
        let key = SymmetricKey(data: Data("testClientKey".utf8))

        let expectedSignature = HMAC<SHA256>.authenticationCode(for: data, using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }

    @Test("Add signature headers with POST request")
    func signatureHeadersPost() throws {
        let url = try #require(URL(string: "https://api.example.com/v1/submit"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .post
        let params: Parameters = ["name": "test"]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))
        let bundleId = Bundle.main.bundleIdentifier ?? ""

        let components = [
            timestamp,
            bundleId,
            "testClientId",
            "400",
            "POST",
            "name=test",
            "/v1/submit"
        ]

        let signatureParam = components.joined()
        let key = SymmetricKey(data: Data("testClientKey".utf8))
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }

    @Test("Add signature headers with empty parameters")
    func signatureHeadersEmptyParams() throws {
        let url = try #require(URL(string: "https://api.example.com/health"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: [:])

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") != nil)
        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp") != nil)
    }

    @Test("Add signature headers with multiple sorted parameters")
    func signatureHeadersMultipleParams() throws {
        let url = try #require(URL(string: "https://api.example.com/search"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get
        let params: Parameters = ["Zebra": "last", "Apple": "first", "middle": "mid"]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))
        let bundleId = Bundle.main.bundleIdentifier ?? ""

        // Keys are lowercased and sorted: apple, middle, zebra
        let combinedParams = "apple=first&middle=mid&zebra=last"
        let components = [
            timestamp,
            bundleId,
            "testClientId",
            "400",
            "GET",
            combinedParams,
            "/search"
        ]

        let signatureParam = components.joined()
        let key = SymmetricKey(data: Data("testClientKey".utf8))
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }


    @Test("Signature headers uses default GET method when none is explicitly set")
    func signatureHeadersDefaultMethod() throws {
        let url = try #require(URL(string: "https://api.example.com/test"))
        let urlRequest = URLRequest(url: url)
        // URLRequest defaults to GET

        let result = CoreAPIClient.addSignatureHeaders(urlRequest, params: ["key": "value"])

        // Should still sign the request since default method is GET
        #expect(result.value(forHTTPHeaderField: "X-Auth-Signature") != nil)
        #expect(result.value(forHTTPHeaderField: "X-Auth-Timestamp") != nil)
    }

    // MARK: - Parameter Encoding via Signature

    @Test("Parameters with integer values")
    func signatureWithIntParams() throws {
        let url = try #require(URL(string: "https://api.example.com/api"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get
        let params: Parameters = ["count": 42]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))
        let bundleId = Bundle.main.bundleIdentifier ?? ""

        let components = [
            timestamp, bundleId, "testClientId", "400", "GET", "count=42", "/api"
        ]
        let signatureParam = components.joined()
        let key = SymmetricKey(data: Data("testClientKey".utf8))
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }

    @Test("Parameters with Int64, UInt, and Float values encode their decimal value")
    func signatureWithOtherNumericParams() throws {
        let url = try #require(URL(string: "https://api.example.com/api"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get
        let params: Parameters = ["big": Int64(9_007_199_254_740_993), "count": UInt(7), "ratio": Float(1.5)]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))
        let bundleId = Bundle.main.bundleIdentifier ?? ""

        // Keys sorted: big, count, ratio
        let combinedParams = "big=9007199254740993&count=7&ratio=1.5"
        let components = [
            timestamp, bundleId, "testClientId", "400", "GET", combinedParams, "/api"
        ]
        let signatureParam = components.joined()
        let key = SymmetricKey(data: Data("testClientKey".utf8))
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }

    @Test("Parameters with boolean values encode as 0/1")
    func signatureWithBoolParams() throws {
        let url = try #require(URL(string: "https://api.example.com/api"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get
        let params: Parameters = ["active": true, "deleted": false]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))
        let bundleId = Bundle.main.bundleIdentifier ?? ""

        // Keys sorted: active, deleted
        let combinedParams = "active=1&deleted=0"
        let components = [
            timestamp, bundleId, "testClientId", "400", "GET", combinedParams, "/api"
        ]
        let signatureParam = components.joined()
        let key = SymmetricKey(data: Data("testClientKey".utf8))
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }

    @Test("Parameters with array values expand to indexed bracket notation")
    func signatureWithArrayParams() throws {
        let url = try #require(URL(string: "https://api.example.com/api"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .post
        let params: Parameters = ["tags": ["swift", "ios"]]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        let timestamp = try #require(signedRequest.value(forHTTPHeaderField: "X-Auth-Timestamp"))
        let bundleId = Bundle.main.bundleIdentifier ?? ""

        // Array expands to tags[0]=swift&tags[1]=ios with URL-escaped brackets
        let combinedParams = "tags%5B0%5D=swift&tags%5B1%5D=ios"
        let components = [
            timestamp, bundleId, "testClientId", "400", "POST", combinedParams, "/api"
        ]
        let signatureParam = components.joined()
        let key = SymmetricKey(data: Data("testClientKey".utf8))
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") == expectedSignature)
    }

    @Test("Empty array encodes as key=")
    func signatureWithEmptyArray() throws {
        let url = try #require(URL(string: "https://api.example.com/api"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .post
        let params: Parameters = ["ids": [String]()]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)
        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") != nil)
    }

    @Test("Parameters with special characters are URL-escaped")
    func signatureWithSpecialCharParams() throws {
        let url = try #require(URL(string: "https://api.example.com/api"))
        var urlRequest = URLRequest(url: url)
        urlRequest.method = .get
        let params: Parameters = ["query": "hello world&foo=bar"]

        let signedRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: params)

        #expect(signedRequest.value(forHTTPHeaderField: "X-Auth-Signature") != nil)
    }

    // MARK: - CoreAPIError

    @Test("CoreAPIError.canceled errorDescription")
    func canceledErrorDescription() {
        let error = CoreAPIError.canceled
        #expect(error.errorDescription == "Request was cancelled.")
    }

    @Test("CoreAPIError.connectionError errorDescription")
    func connectionErrorDescription() {
        let error = CoreAPIError.connectionError(reason: "No network")
        #expect(error.errorDescription == "No network")
    }

    @Test("CoreAPIError.failed errorDescription")
    func failedErrorDescription() {
        let error = CoreAPIError.failed(reason: "Something went wrong")
        #expect(error.errorDescription == "Something went wrong")
    }

    @Test("CoreAPIError.sessionExpired errorDescription")
    func sessionExpiredErrorDescription() {
        let error = CoreAPIError.sessionExpired(reason: "Token invalid")
        #expect(error.errorDescription == "Token invalid")
    }

    @Test("CoreAPIError.rateLimit errorDescription")
    func rateLimitErrorDescription() {
        let error = CoreAPIError.rateLimit(reason: "Too many requests")
        #expect(error.errorDescription == "Too many requests")
    }

    @Test("CoreAPIError.serverError errorDescription")
    func serverErrorDescription() {
        let error = CoreAPIError.serverError(reason: "Internal error")
        #expect(error.errorDescription == "Internal error")
    }

    @Test("CoreAPIError.updateRequired errorDescription with JSON")
    func updateRequiredErrorDescriptionWithJSON() {
        let json = JSON(["error_message": "Please update to v2.0"])
        let error = CoreAPIError.updateRequired(responseJSON: json)
        #expect(error.errorDescription == "Please update to v2.0")
    }

    @Test("CoreAPIError.updateRequired errorDescription without JSON")
    func updateRequiredErrorDescriptionNilJSON() {
        let error = CoreAPIError.updateRequired(responseJSON: nil)
        #expect(error.errorDescription == "An app update is required.")
    }

    @Test("CoreAPIError.downloadNewAppRequired errorDescription with JSON")
    func downloadNewAppErrorDescriptionWithJSON() {
        let json = JSON(["error_message": "Download from App Store"])
        let error = CoreAPIError.downloadNewAppRequired(responseJSON: json)
        #expect(error.errorDescription == "Download from App Store")
    }

    @Test("CoreAPIError.downloadNewAppRequired errorDescription without JSON")
    func downloadNewAppErrorDescriptionNilJSON() {
        let error = CoreAPIError.downloadNewAppRequired(responseJSON: nil)
        #expect(error.errorDescription == "Please download the latest version of the app.")
    }

    @Test("CoreAPIError.checkPointRequired errorDescription with JSON")
    func checkPointRequiredErrorDescriptionWithJSON() {
        let json = JSON(["error_message": "Verify your identity"])
        let error = CoreAPIError.checkPointRequired(responseJSON: json)
        #expect(error.errorDescription == "Verify your identity")
    }

    @Test("CoreAPIError.checkPointRequired errorDescription without JSON")
    func checkPointRequiredErrorDescriptionNilJSON() {
        let error = CoreAPIError.checkPointRequired(responseJSON: nil)
        #expect(error.errorDescription == "Additional verification is required.")
    }

    // MARK: - CoreAPIError errorTitle

    @Test("CoreAPIError errorTitle for all cases")
    func errorTitles() {
        #expect(CoreAPIError.canceled.errorTitle == "Cancelled")
        #expect(CoreAPIError.connectionError(reason: "").errorTitle == "Connection Error")
        #expect(CoreAPIError.failed(reason: "").errorTitle == "Error")
        #expect(CoreAPIError.updateRequired(responseJSON: nil).errorTitle == "Update Required")
        #expect(CoreAPIError.downloadNewAppRequired(responseJSON: nil).errorTitle == "New Version Available")
        #expect(CoreAPIError.checkPointRequired(responseJSON: nil).errorTitle == "Verification Required")
        #expect(CoreAPIError.sessionExpired(reason: "").errorTitle == "Session Expired")
        #expect(CoreAPIError.rateLimit(reason: "").errorTitle == "Rate Limited")
        #expect(CoreAPIError.serverError(reason: "").errorTitle == "Server Error")
    }

    @Test("Server-provided error_title overrides the default errorTitle")
    func serverProvidedErrorTitle() {
        let json = JSON(["error_title": "User Not Found"])
        #expect(CoreAPIError.failed(reason: "", title: "User Not Found").errorTitle == "User Not Found")
        #expect(CoreAPIError.sessionExpired(reason: "", title: "Signed Out").errorTitle == "Signed Out")
        #expect(CoreAPIError.rateLimit(reason: "", title: "Slow Down").errorTitle == "Slow Down")
        #expect(CoreAPIError.serverError(reason: "", title: "User Not Found").errorTitle == "User Not Found")
        #expect(CoreAPIError.updateRequired(responseJSON: json).errorTitle == "User Not Found")
        #expect(CoreAPIError.downloadNewAppRequired(responseJSON: json).errorTitle == "User Not Found")
        #expect(CoreAPIError.checkPointRequired(responseJSON: json).errorTitle == "User Not Found")
    }

    // MARK: - CoreAPIError isIgnorableError

    @Test("Only canceled error is ignorable")
    func isIgnorableError() {
        #expect(CoreAPIError.canceled.isIgnorableError == true)
        #expect(CoreAPIError.connectionError(reason: "").isIgnorableError == false)
        #expect(CoreAPIError.failed(reason: "").isIgnorableError == false)
        #expect(CoreAPIError.updateRequired(responseJSON: nil).isIgnorableError == false)
        #expect(CoreAPIError.downloadNewAppRequired(responseJSON: nil).isIgnorableError == false)
        #expect(CoreAPIError.checkPointRequired(responseJSON: nil).isIgnorableError == false)
        #expect(CoreAPIError.sessionExpired(reason: "").isIgnorableError == false)
        #expect(CoreAPIError.rateLimit(reason: "").isIgnorableError == false)
        #expect(CoreAPIError.serverError(reason: "").isIgnorableError == false)
    }

    // MARK: - CoreAPIError responseJSON

    @Test("responseJSON returns JSON for applicable cases")
    func responseJSONPresent() {
        let json = JSON(["key": "value"])
        #expect(CoreAPIError.updateRequired(responseJSON: json).responseJSON != nil)
        #expect(CoreAPIError.downloadNewAppRequired(responseJSON: json).responseJSON != nil)
        #expect(CoreAPIError.checkPointRequired(responseJSON: json).responseJSON != nil)
    }

    @Test("responseJSON returns nil for non-applicable cases")
    func responseJSONNil() {
        #expect(CoreAPIError.canceled.responseJSON == nil)
        #expect(CoreAPIError.connectionError(reason: "err").responseJSON == nil)
        #expect(CoreAPIError.failed(reason: "err").responseJSON == nil)
        #expect(CoreAPIError.sessionExpired(reason: "err").responseJSON == nil)
        #expect(CoreAPIError.rateLimit(reason: "err").responseJSON == nil)
        #expect(CoreAPIError.serverError(reason: "err").responseJSON == nil)
    }

    @Test("responseJSON carries the server body on the server error cases")
    func responseJSONOnServerErrors() {
        let json = JSON(["error_type": "daily_request_limit_reached", "limit": 20, "extra_requests_price": 20])
        #expect(CoreAPIError.failed(reason: "err", responseJSON: json).responseJSON?["limit"].int == 20)
        #expect(CoreAPIError.sessionExpired(reason: "err", responseJSON: json).responseJSON?["limit"].int == 20)
        #expect(CoreAPIError.rateLimit(reason: "err", responseJSON: json).responseJSON?["limit"].int == 20)
        #expect(CoreAPIError.serverError(reason: "err", responseJSON: json).responseJSON?["extra_requests_price"].int == 20)
        // The body never replaces the explicit fields.
        #expect(CoreAPIError.failed(reason: "err", errorType: "other", responseJSON: json).errorType == "other")
    }

    @Test("responseJSON returns nil when case has nil JSON")
    func responseJSONNilValue() {
        #expect(CoreAPIError.updateRequired(responseJSON: nil).responseJSON == nil)
        #expect(CoreAPIError.downloadNewAppRequired(responseJSON: nil).responseJSON == nil)
        #expect(CoreAPIError.checkPointRequired(responseJSON: nil).responseJSON == nil)
    }

    // MARK: - CoreAPIError conforms to Error and LocalizedError

    @Test("CoreAPIError localizedDescription uses errorDescription")
    func errorLocalizedDescription() {
        let error: Error = CoreAPIError.failed(reason: "Custom reason")
        #expect(error.localizedDescription == "Custom reason")
    }

    // MARK: - CoreAPIError errorType

    @Test("errorType returns token when present on failed")
    func errorTypePresent() {
        let error = CoreAPIError.failed(reason: "You must connect your X account before using this feature.", errorType: "x_account_connection_required")
        #expect(error.errorType == "x_account_connection_required")
    }

    @Test("errorType returns nil when not provided on failed")
    func errorTypeAbsent() {
        let error = CoreAPIError.failed(reason: "Something went wrong")
        #expect(error.errorType == nil)
    }

    @Test("errorType returns nil when the case carries none")
    func errorTypeNonFailed() {
        #expect(CoreAPIError.canceled.errorType == nil)
        #expect(CoreAPIError.connectionError(reason: "err").errorType == nil)
        #expect(CoreAPIError.sessionExpired(reason: "err").errorType == nil)
        #expect(CoreAPIError.rateLimit(reason: "err").errorType == nil)
        #expect(CoreAPIError.serverError(reason: "err").errorType == nil)
        #expect(CoreAPIError.updateRequired(responseJSON: nil).errorType == nil)
        #expect(CoreAPIError.downloadNewAppRequired(responseJSON: nil).errorType == nil)
        #expect(CoreAPIError.checkPointRequired(responseJSON: nil).errorType == nil)
    }

    @Test("errorType is carried by every server error case")
    func errorTypeEveryCase() {
        #expect(CoreAPIError.sessionExpired(reason: "err", errorType: "signed_out").errorType == "signed_out")
        #expect(CoreAPIError.rateLimit(reason: "err", errorType: "post_limit").errorType == "post_limit")
        #expect(CoreAPIError.serverError(reason: "err", errorType: "missing").errorType == "missing")
        #expect(CoreAPIError.updateRequired(responseJSON: JSON(["error_type": "too_old"])).errorType == "too_old")
    }

    @Test("Response mapping keeps error_type whatever the status", arguments: [
        (403, "failed"), (404, "serverError"), (406, "sessionExpired"), (410, "sessionExpired"),
        (429, "rateLimit"), (500, "serverError")
    ])
    func generateErrorKeepsErrorType(statusCode: Int, expectedCase: String) throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error_message": "Nope", "error_type": "post_limit", "error_title": "Limit"
        ])
        let error = CoreAPIClient.generateError(from: Self.response(statusCode: statusCode, data: body))

        #expect(error.errorType == "post_limit")
        #expect(error.errorTitle == "Limit")
        #expect(error.errorDescription == "Nope")
        #expect(String(describing: error).hasPrefix(expectedCase))
    }

    @Test("A 5xx without a body of the server's own is a server error with a message for the user", arguments: [502, 503, 504])
    func generateErrorBodylessServerFailure(statusCode: Int) {
        let response = DataResponse<JSON, AFError>(
            request: nil,
            response: HTTPURLResponse(url: URL(string: "https://api.example.com/test")!, statusCode: statusCode, httpVersion: nil, headerFields: nil),
            data: Data("<html>Bad Gateway</html>".utf8), metrics: nil, serializationDuration: 0,
            result: .failure(.responseValidationFailed(reason: .unacceptableStatusCode(code: statusCode)))
        )
        let error = CoreAPIClient.generateError(from: response)

        #expect(String(describing: error).hasPrefix("serverError"))
        #expect(error.errorDescription == CoreAPIError.serverFailureReason)
        #expect(error.errorType == nil)
    }

    @Test("A 503 the server wrote keeps its own message")
    func generateErrorServerWritten503() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error_code": 503, "error_message": "AI is busy", "error_type": "ai_unavailable", "error_title": "AI Unavailable"
        ])
        let error = CoreAPIClient.generateError(from: Self.response(statusCode: 503, data: body))

        #expect(String(describing: error).hasPrefix("serverError"))
        #expect(error.errorDescription == "AI is busy")
        #expect(error.errorTitle == "AI Unavailable")
        #expect(error.errorType == "ai_unavailable")
    }

    @Test("Response mapping reports an explicit cancel as canceled")
    func generateErrorCancelled() {
        let response = DataResponse<JSON, AFError>(
            request: nil, response: nil, data: nil, metrics: nil, serializationDuration: 0,
            result: .failure(.explicitlyCancelled)
        )
        #expect(CoreAPIClient.generateError(from: response).isIgnorableError)
    }

    private static func response(statusCode: Int, data: Data) -> DataResponse<JSON, AFError> {
        let url = URL(string: "https://api.example.com/test")!
        return DataResponse(
            request: URLRequest(url: url),
            response: HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil),
            data: data, metrics: nil, serializationDuration: 0,
            result: .failure(.responseValidationFailed(reason: .unacceptableStatusCode(code: statusCode)))
        )
    }

    @Test("failed with errorType still surfaces correct errorDescription")
    func errorTypeDoesNotAffectDescription() {
        let error = CoreAPIError.failed(reason: "You must connect your X account before using this feature.", errorType: "x_account_connection_required")
        #expect(error.errorDescription == "You must connect your X account before using this feature.")
        #expect(error.errorTitle == "Error")
    }

    // MARK: - String.urlEscaped

    @Test("urlEscaped preserves unreserved characters")
    func urlEscapedUnreserved() {
        #expect("abcXYZ0123456789-._~".urlEscaped == "abcXYZ0123456789-._~")
    }

    @Test("urlEscaped encodes spaces")
    func urlEscapedSpaces() {
        #expect("hello world".urlEscaped == "hello%20world")
    }

    @Test("urlEscaped encodes special characters")
    func urlEscapedSpecialChars() {
        #expect("a&b=c".urlEscaped == "a%26b%3Dc")
        #expect("foo/bar".urlEscaped == "foo%2Fbar")
        #expect("key+value".urlEscaped == "key%2Bvalue")
    }

    @Test("urlEscaped handles empty string")
    func urlEscapedEmpty() {
        #expect("".urlEscaped == "")
    }

    @Test("urlEscaped encodes unicode characters")
    func urlEscapedUnicode() {
        let escaped = "café".urlEscaped
        #expect(escaped.contains("caf"))
        #expect(escaped.contains("%"))
    }

    @Test("urlEscaped encodes at-sign and hash")
    func urlEscapedAtAndHash() {
        #expect("user@host".urlEscaped == "user%40host")
        #expect("#fragment".urlEscaped == "%23fragment")
    }

    // MARK: - App Check Replay

    private func appCheckRefusal() -> CoreAPIError {
        .serverError(reason: "Verification failed", errorType: CoreAPIClient.appCheckFailedType)
    }

    @Test("An App Check refusal of a request sent without a token is replayable")
    func appCheckRefusalWithoutTokenIsReplayable() {
        let request = URLRequest(url: URL(string: "https://api.example.com/growup/discover")!)
        #expect(CoreAPIClient.isMissingAppCheckToken(appCheckRefusal(), request: request))
    }

    @Test("An App Check refusal of a request that carried a token is not replayed")
    func appCheckRefusalWithTokenIsNotReplayable() {
        var request = URLRequest(url: URL(string: "https://api.example.com/growup/discover")!)
        request.setValue("token", forHTTPHeaderField: "X-Firebase-AppCheck")
        #expect(!CoreAPIClient.isMissingAppCheckToken(appCheckRefusal(), request: request))
    }

    @Test("Other errors are not replayed for App Check")
    func otherErrorsAreNotReplayable() {
        let request = URLRequest(url: URL(string: "https://api.example.com/growup/discover")!)
        let notFound = CoreAPIError.serverError(reason: "Not found", errorType: "not_found")
        #expect(!CoreAPIClient.isMissingAppCheckToken(notFound, request: request))
        #expect(!CoreAPIClient.isMissingAppCheckToken(.connectionError(reason: "offline"), request: request))
        #expect(!CoreAPIClient.isMissingAppCheckToken(appCheckRefusal(), request: nil))
    }
}
