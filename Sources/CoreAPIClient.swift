import Alamofire
import CryptoKit
@preconcurrency import SwiftyJSON
import Foundation
import HTTPStatusCodes
import os

// MARK: - CoreAPIError

/// Errors returned by `CoreAPIClient`.
///
/// Every server error case carries the body's `error_type`, so a caller can key on `errorType`
/// whatever HTTP status the server chose, and the whole JSON body as `responseJSON` when the
/// server sent one, for the structured fields a specific error comes with (update URLs, a
/// limit and the rows behind it, a price and the balance).
public enum CoreAPIError: Error, LocalizedError {

    /// The request was explicitly cancelled, by `cancel()` or by cancelling the calling Task.
    case canceled
    /// A network-level failure prevented the request from completing.
    case connectionError(reason: String)
    /// The server responded with an error the client does not handle specially.
    /// - `errorType`: an optional machine-readable token from the server's `error_type` field
    ///   (e.g. `"x_account_connection_required"`) that callers can use to take targeted action.
    /// - `title`: an optional human-readable title from the server's `error_title` field,
    ///   shown as the alert title instead of the generic default.
    /// - `responseJSON`: the server's whole body, for the fields a specific error carries.
    case failed(reason: String, errorType: String? = nil, title: String? = nil, responseJSON: JSON? = nil)
    /// The server requires the app to be updated before continuing.
    case updateRequired(responseJSON: JSON?)
    /// The server requires the user to download a replacement app.
    case downloadNewAppRequired(responseJSON: JSON?)
    /// The server requires a checkpoint/challenge before the request can succeed.
    case checkPointRequired(responseJSON: JSON?)
    /// The session is no longer valid (fatal client error or invalid API token).
    case sessionExpired(reason: String, errorType: String? = nil, title: String? = nil, responseJSON: JSON? = nil)
    /// The client has been rate-limited by the server.
    case rateLimit(reason: String, errorType: String? = nil, title: String? = nil, responseJSON: JSON? = nil)
    /// The requested resource was not found or the server encountered an internal error.
    case serverError(reason: String, errorType: String? = nil, title: String? = nil, responseJSON: JSON? = nil)

    // MARK: - LocalizedError

    public var errorDescription: String? {
        switch self {
        case .canceled:
            return String(localized: "Request was cancelled.", bundle: .module, comment: "Error message for a cancelled request")
        case .connectionError(let reason),
             .failed(let reason, _, _, _),
             .sessionExpired(let reason, _, _, _),
             .rateLimit(let reason, _, _, _),
             .serverError(let reason, _, _, _):
            return reason
        case .updateRequired(let json):
            return json?["error_message"].string ?? String(localized: "An app update is required.", bundle: .module, comment: "Error message when the server requires an app update")
        case .downloadNewAppRequired(let json):
            return json?["error_message"].string ?? String(localized: "Please download the latest version of the app.", bundle: .module, comment: "Error message when the server requires a replacement app")
        case .checkPointRequired(let json):
            return json?["error_message"].string ?? String(localized: "Additional verification is required.", bundle: .module, comment: "Error message when the server requires a checkpoint")
        }
    }

    // MARK: - DisplayableError

    public var errorTitle: String {
        switch self {
        case .canceled:
            return String(localized: "Cancelled", bundle: .module, comment: "Error title for a cancelled request")
        case .connectionError:
            return String(localized: "Connection Error", bundle: .module, comment: "Error title for a network failure")
        case .failed(_, _, let title, _):
            return title ?? String(localized: "Error", bundle: .module, comment: "Generic error title")
        case .updateRequired(let json):
            return json?["error_title"].string ?? String(localized: "Update Required", bundle: .module, comment: "Error title when the server requires an app update")
        case .downloadNewAppRequired(let json):
            return json?["error_title"].string ?? String(localized: "New Version Available", bundle: .module, comment: "Error title when the server requires a replacement app")
        case .checkPointRequired(let json):
            return json?["error_title"].string ?? String(localized: "Verification Required", bundle: .module, comment: "Error title when the server requires a checkpoint")
        case .sessionExpired(_, _, let title, _):
            return title ?? String(localized: "Session Expired", bundle: .module, comment: "Error title when the session is no longer valid")
        case .rateLimit(_, _, let title, _):
            return title ?? String(localized: "Rate Limited", bundle: .module, comment: "Error title when the server throttles requests")
        case .serverError(_, _, let title, _):
            return title ?? String(localized: "Server Error", bundle: .module, comment: "Error title for a server failure")
        }
    }
    
    public var isIgnorableError: Bool {
        if case .canceled = self { return true }
        return false
    }
    
    // MARK: - Helpers
    
    /// The raw JSON body returned by the server, when available: the fields a specific error
    /// carries beyond its type and message (`error_type`, `error_message` and `error_title`
    /// included). Nil for a request that never reached the server, and for an empty or
    /// non-JSON body.
    public var responseJSON: JSON? {
        switch self {
        case .updateRequired(let json),
             .downloadNewAppRequired(let json),
             .checkPointRequired(let json),
             .failed(_, _, _, let json),
             .sessionExpired(_, _, _, let json),
             .rateLimit(_, _, _, let json),
             .serverError(_, _, _, let json):
            return json
        case .canceled, .connectionError:
            return nil
        }
    }

    /// A machine-readable error type token returned by the server, when available.
    ///
    /// Populated from the server's `error_type` field (e.g. `"x_account_connection_required"`).
    /// Callers can inspect this to take targeted action without parsing the human-readable message.
    public var errorType: String? {
        switch self {
        case .failed(_, let errorType, _, _),
             .sessionExpired(_, let errorType, _, _),
             .rateLimit(_, let errorType, _, _),
             .serverError(_, let errorType, _, _):
            return errorType
        case .updateRequired(let json),
             .downloadNewAppRequired(let json),
             .checkPointRequired(let json):
            return json?["error_type"].string
        case .canceled, .connectionError:
            return nil
        }
    }

    /// The message for a 5xx that came without one of the server's own.
    static var serverFailureReason: String {
        String(localized: "Something went wrong on our end. Please try again in a moment.", bundle: .module, comment: "Error message for a server failure that came without a message")
    }

    /// The message for a request that never reached the server.
    static var connectionFailureReason: String {
        String(localized: "Please check your network connection.", bundle: .module, comment: "Error message for a network failure")
    }
}

// MARK: - CoreAPIClient

public enum RequestPriority {
    case `default`
    case low
}

public final class CoreAPIClient: Sendable {

    // MARK: - Configuration
    
    public struct Configuration {
        nonisolated(unsafe) public static var baseURLString = ""
        nonisolated(unsafe) public static var appName = ""
        nonisolated(unsafe) public static var clientVersion = ""
        nonisolated(unsafe) public static var clientId = ""
        nonisolated(unsafe) public static var clientKey = ""
        nonisolated(unsafe) public static var userAgent = ""
        
        /// Reports whether the device currently has network connectivity.
        /// When this returns `false`, requests fail immediately with `.connectionError`
        /// instead of waiting for a URLSession timeout. Defaults to always-reachable so
        /// the client works out of the box; wire this to a real reachability source at
        /// app startup (e.g. `NWPathMonitor`).
        nonisolated(unsafe) public static var isReachable: @Sendable () -> Bool = { true }

        private static let tokenLock = OSAllocatedUnfairLock(initialState: (account: String?.none, device: String?.none))
        
        public static var accountAuthToken: String? {
            get { tokenLock.withLock { $0.account } }
            set { tokenLock.withLock { $0.account = newValue } }
        }
        
        public static var deviceId: String? {
            get { tokenLock.withLock { $0.device } }
            set { tokenLock.withLock { $0.device = newValue } }
        }
        
        public static func reset() {
            tokenLock.withLock { state in
                state.account = nil
            }
        }
    }
    
    // MARK: - Setup
    
    public static func setup(
        baseURLString: String,
        appName: String,
        clientVersion: String,
        clientId: String,
        clientKey: String,
        userAgent: String
    ) {
        Configuration.baseURLString = baseURLString
        Configuration.appName = appName
        Configuration.clientVersion = clientVersion
        Configuration.clientId = clientId
        Configuration.clientKey = clientKey
        Configuration.userAgent = userAgent
    }
    
    public static func setTokens(account: String?, device: String?) {
        if let account { Configuration.accountAuthToken = account }
        if let device { Configuration.deviceId = device }
    }
    
    // MARK: - Initialization
    
    private let sessionManager: Session
    private let interceptor = CoreAPIInterceptor()
    private let transientRetrier: TransientNetworkRetrier

    /// - Parameters:
    ///   - requestTimeout: seconds a request may go without receiving any data before it fails
    ///     (`timeoutIntervalForRequest`). The server sends nothing until it has an answer, so this
    ///     is the effective limit on how long one call may take to produce a response.
    ///   - resourceTimeout: seconds the whole transfer may take (`timeoutIntervalForResource`).
    ///   - retriesTransientFailures: whether a transient failure is replayed once automatically.
    ///     A request that never left the device is replayed for every method; a timeout, dropped
    ///     connection or retryable 5xx only for idempotent ones, since the server may already
    ///     have processed a POST. Pass `false` when even a replayed GET could repeat expensive
    ///     work (e.g. LLM generation), so the caller surfaces the failure and the user decides.
    ///
    /// The defaults suit ordinary API calls. Long-running work belongs on a client of its own with
    /// longer limits, so the rest of an app's requests still fail promptly.
    public init(requestTimeout: TimeInterval = 15, resourceTimeout: TimeInterval = 20, retriesTransientFailures: Bool = true) {
        transientRetrier = TransientNetworkRetrier(maxRetryCount: retriesTransientFailures ? 1 : 0)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout

        let composed = Interceptor(adapters: [interceptor], retriers: [transientRetrier])

        self.sessionManager = Session(
            configuration: configuration,
            delegate: SessionDelegate(),
            interceptor: composed
        )
    }

    public func cancel() {
        sessionManager.cancelAllRequests()
        transientRetrier.isReloadingCancelled = true
    }
    
    // MARK: - Request
    
    /// Cancelling the calling Task cancels the request, which then throws `.canceled`.
    @discardableResult
    public func request(
        _ path: String,
        method: HTTPMethod = .get,
        parameters: Parameters = [:],
        priority: RequestPriority = .default
    ) async throws(CoreAPIError) -> JSON {

        guard Configuration.isReachable() else {
            throw CoreAPIError.connectionError(reason: CoreAPIError.connectionFailureReason)
        }

        // A prior cancel() only applies to requests in flight at that time.
        transientRetrier.isReloadingCancelled = false

        // Built per attempt: a replay carries its own timestamp and signature.
        let send = { () async throws(CoreAPIError) -> DataResponse<JSON, AFError> in
            let urlRequest: URLRequest
            do {
                urlRequest = try CoreAPIClient.buildURLRequest(method: method, path: path, parameters: parameters, priority: priority)
            } catch {
                throw CoreAPIError.failed(reason: "Failed to create URLRequest: \(error.localizedDescription)")
            }

            return await self.sessionManager.request(urlRequest)
                .validate()
                .serializingDecodable(JSON.self, automaticallyCancelling: true)
                .response
        }

        return try await Self.value(of: await send(), replayingWith: send)
    }

    // MARK: - Upload

    @discardableResult
    public func upload(
        _ path: String,
        data: Data,
        fileName: String,
        mimeType: String,
        parameters: Parameters = [:]
    ) async throws(CoreAPIError) -> JSON {

        guard Configuration.isReachable() else {
            throw CoreAPIError.connectionError(reason: CoreAPIError.connectionFailureReason)
        }

        // A prior cancel() only applies to requests in flight at that time.
        transientRetrier.isReloadingCancelled = false

        guard let baseURL = URL(string: Configuration.baseURLString) else {
            throw CoreAPIError.failed(reason: "Invalid base URL")
        }

        let send = { () async throws(CoreAPIError) -> DataResponse<JSON, AFError> in
            var urlRequest = URLRequest(url: baseURL.appendingPathComponent(path))
            urlRequest.method = .post
            urlRequest = CoreAPIClient.addSignatureHeaders(urlRequest, params: parameters)

            return await self.sessionManager.upload(
                multipartFormData: { multipart in
                    for (key, value) in parameters {
                        let stringValue: String
                        switch value {
                        case let s as String: stringValue = s
                        case let b as Bool: stringValue = b ? "1" : "0"
                        default: stringValue = "\(value)"
                        }
                        if let fieldData = stringValue.data(using: .utf8) {
                            multipart.append(fieldData, withName: key)
                        }
                    }
                    multipart.append(data, withName: "file", fileName: fileName, mimeType: mimeType)
                },
                with: urlRequest
            )
            .validate()
            .serializingDecodable(JSON.self, automaticallyCancelling: true)
            .response
        }

        return try await Self.value(of: await send(), replayingWith: send)
    }

    // MARK: - App Check Replay

    /// `error_type` the server answers with when it refuses a request over App Check.
    static let appCheckFailedType = "app_check_failed"

    /// How long a refused request waits for the App Check token before it is given up on.
    private static let appCheckReplayTimeout: Duration = .seconds(10)

    /// The response's value, or its error. A request the server refused because it carried no
    /// App Check token is sent once more when the token can be had after all: the interceptor
    /// only waits a few seconds for it, so on a slow connection the first requests after a
    /// cold start or a token expiry go out without one. The server refuses before it does any
    /// work, so the replay is safe for every method. A request that did carry a token is not
    /// replayed: the same token would be refused again.
    private static func value(
        of response: DataResponse<JSON, AFError>,
        replayingWith send: () async throws(CoreAPIError) -> DataResponse<JSON, AFError>
    ) async throws(CoreAPIError) -> JSON {
        if case .success(let value) = response.result { return value }

        let error = generateError(from: response)
        guard isMissingAppCheckToken(error, request: response.request),
              await CoreAPIInterceptor.appCheckToken(timeout: appCheckReplayTimeout) != nil
        else { throw error }

        let replay = try await send()
        if case .success(let value) = replay.result { return value }
        throw generateError(from: replay)
    }

    /// Whether `error` is the server's App Check refusal of a request sent without a token.
    static func isMissingAppCheckToken(_ error: CoreAPIError, request: URLRequest?) -> Bool {
        guard error.errorType == appCheckFailedType, let request else { return false }
        return (request.value(forHTTPHeaderField: CoreAPIInterceptor.appCheckHeader) ?? "").isEmpty
    }

    // MARK: - Helpers (Signature & Encoding)
    
    private enum BuildError: Error { case invalidBaseURL }
    
    private static func buildURLRequest(method: HTTPMethod, path: String, parameters: Parameters, priority: RequestPriority = .default) throws -> URLRequest {
        guard let baseURL = URL(string: Configuration.baseURLString) else {
            throw BuildError.invalidBaseURL
        }

        var urlRequest = URLRequest(url: baseURL.appendingPathComponent(path))
        urlRequest.method = method

        if priority == .low {
            urlRequest.networkServiceType = .background
        }

        urlRequest = addSignatureHeaders(urlRequest, params: parameters)
        
        if method == .get {
            return try URLEncoding.default.encode(urlRequest, with: parameters)
        } else {
            return try JSONEncoding.default.encode(urlRequest, with: parameters)
        }
    }
    
    static func addSignatureHeaders(_ urlRequest: URLRequest, params: Parameters) -> URLRequest {
        var req = urlRequest
        
        guard
            let method = req.method,
            let url = req.url
        else { return req }

        let bundleId = Bundle.main.bundleIdentifier ?? ""
        
        let timestamp = String(Int(Date().timeIntervalSince1970))
        
        let components: [String] = [
            timestamp,
            bundleId,
            Configuration.clientId,
            Configuration.clientVersion,
            method.rawValue,
            combinedParameters(params),
            url.path
        ]
        
        let signatureParam = components.joined()
        
        if let keyData = Configuration.clientKey.data(using: .utf8) {
            let key = SymmetricKey(data: keyData)
            let signature = HMAC<SHA256>.authenticationCode(for: Data(signatureParam.utf8), using: key)
            let hex = signature.map { String(format: "%02x", $0) }.joined()
            req.headers.add(name: "X-Auth-Signature", value: hex)
        }
        
        req.headers.add(name: "X-Auth-Timestamp", value: timestamp)
        req.headers.add(name: "X-Auth-Version", value: Configuration.clientVersion)
        req.headers.add(name: "X-Auth-Client-ID", value: Configuration.clientId)
        req.headers.add(name: "X-App-Name", value: Configuration.appName)
        
        if !Configuration.userAgent.isEmpty {
            req.headers.add(.userAgent(Configuration.userAgent))
        }
        
        return req
    }
    
    private static func combinedParameters(_ params: Parameters) -> String {
        var lowered: [String: Any?] = [:]
        for (k, v) in params { lowered[k.lowercased()] = v }
        let sortedKeys = lowered.keys.sorted()
        
        var parts: [String] = []
        for key in sortedKeys {
            let value = lowered[key] ?? ""
            let encoded = encode(key, value: value)
            if !encoded.isEmpty { parts.append(encoded) }
        }
        return parts.joined(separator: "&")
    }
    
    private static func encode(_ key: String, value: Any?) -> String {
        let k = key.urlEscaped
        switch value {
        case let dict as [String: Any]:
            if dict.isEmpty { return "\(k)=" }
            if let json = compactJSONString(dict) { return "\(k)=\(json.urlEscaped)" }
            return "\(k)="
        case let array as [Any]:
            if array.isEmpty { return "\(k)=" }
            var pairs: [String] = []
            for (i, element) in array.enumerated() {
                let encoded = encode("\(key)[\(i)]", value: element)
                if !encoded.isEmpty { pairs.append(encoded) }
            }
            return pairs.joined(separator: "&")
        case let s as String: return "\(k)=\(s.urlEscaped)"
        case let b as Bool: return "\(k)=\(b ? 1 : 0)"
        case let i as any BinaryInteger: return "\(k)=\(i)"
        case let f as any BinaryFloatingPoint: return "\(k)=\(f)"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "\(k)=\(n.boolValue ? 1 : 0)" }
            else { return "\(k)=\(n.stringValue)" }
        case .none: return "\(k)="
        default: return "\(k)="
        }
    }

    /// Produces compact JSON with sorted dictionary keys, using `JSONSerialization` directly
    /// to avoid any conversion quirks from third-party JSON libraries.
    private static func compactJSONString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8)
        else { return nil }
        return string
    }
    
    static func generateError<T>(from response: DataResponse<T, AFError>) -> CoreAPIError {
        if let afError = response.error {
            if afError.isExplicitlyCancelledError { return .canceled }
            if afError.isSessionTaskError { return .connectionError(reason: CoreAPIError.connectionFailureReason) }
        }
        
        var responseJSON: JSON?
        if let data = response.data { responseJSON = try? JSON(data: data) }
        
        // What the server says it is: the body's `error_code`, else the HTTP status.
        let statusCode = responseJSON?["error_code"].int ?? response.response?.statusCode

        // A 5xx the API did not write (a 502, 503 or 504 from the load balancer while a deploy
        // rolls over, a gateway's HTML page) has no `error_message`, and Alamofire's own
        // description ("Response status code was unacceptable: 503.") is not for the user.
        let isServerFailure = (statusCode ?? 0) >= 500
        let errorMessage: String = (
            responseJSON?["error_message"].string ??
            (isServerFailure ? CoreAPIError.serverFailureReason : nil) ??
            response.error?.localizedDescription ??
            HTTPURLResponse.localizedString(forStatusCode: response.response?.statusCode ?? 0)
        )
        
        let errorType: String? = responseJSON?["error_type"].string
        let errorTitle: String? = responseJSON?["error_title"].string

        var code: APIStatusCode = .badRequest
        if let intCode = responseJSON?["error_code"].int, let mapped = APIStatusCode(rawValue: intCode) {
            code = mapped
        } else if let httpStatus = response.response?.statusCode, let mapped = APIStatusCode(rawValue: httpStatus) {
            code = mapped
        } else if isServerFailure {
            // Every other 5xx is the server's failure too, not a request the user got wrong.
            code = .internalServerError
        }

        switch code {
        case .updateRequired: return .updateRequired(responseJSON: responseJSON)
        case .downloadNewApp: return .downloadNewAppRequired(responseJSON: responseJSON)
        case .checkPointRequired: return .checkPointRequired(responseJSON: responseJSON)
        case .fatalClientError, .invalidAPIToken: return .sessionExpired(reason: errorMessage, errorType: errorType, title: errorTitle, responseJSON: responseJSON)
        case .rateLimit: return .rateLimit(reason: errorMessage, errorType: errorType, title: errorTitle, responseJSON: responseJSON)
        case .notFound, .internalServerError: return .serverError(reason: errorMessage, errorType: errorType, title: errorTitle, responseJSON: responseJSON)
        case .notice, .clientError: return .failed(reason: errorMessage, errorType: errorType, title: errorTitle, responseJSON: responseJSON)
        default: return .failed(reason: errorMessage, errorType: errorType, title: errorTitle, responseJSON: responseJSON)
        }
    }
    
    private enum APIStatusCode: Int {
        case badRequest = 400
        case clientError = 403
        case notFound = 404
        case invalidAPIToken = 406
        case notice = 407
        case fatalClientError = 410
        case updateRequired = 411
        case checkPointRequired = 422
        case rateLimit = 429
        case downloadNewApp = 430
        case internalServerError = 500
    }
}

extension String {
    var urlEscaped: String {
        let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        let allowed = CharacterSet(charactersIn: unreserved)
        
        return self.addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
