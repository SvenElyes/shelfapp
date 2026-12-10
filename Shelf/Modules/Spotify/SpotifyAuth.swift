import AuthenticationServices
import CryptoKit
import Foundation
import Network
import UIKit

struct SpotifyTokens: Codable, Sendable {
    var access: String
    var refresh: String
    var expires: Date
    /// Spotify refresh tokens die 6 months after sign-in, however often they're used.
    var authorizedAt: Date
}

/// Spotify sign-in (Authorization Code with PKCE, no client secret) and token refresh.
///
/// Spotify only accepts HTTPS or loopback redirect URIs (custom schemes like `shelf://` are reported to fail since 2025),
/// and Universal Links need an entitlement free accounts can't sign. So during sign-in Shelf listens on
/// `127.0.0.1:43821` itself: the login sheet lands there, Shelf takes the code and answers with a redirect to
/// `shelf://spotify/signed-in`, which closes the sheet.
@MainActor @Observable
final class SpotifyAuth {
    static let shared = SpotifyAuth()
    static let clientIDKey = "spotify.clientID"
    nonisolated static let port: UInt16 = 43821
    static let redirectURI = "http://127.0.0.1:43821/callback"
    static let scopes = [
        "user-read-playback-state", "user-modify-playback-state", "user-read-currently-playing",
        "playlist-read-private", "playlist-read-collaborative", "user-library-read",
    ]
    private static let tokenAccount = "spotify.tokens"

    private(set) var tokens: SpotifyTokens?
    var isSignedIn: Bool { tokens != nil }

    private var refreshTask: Task<SpotifyTokens, Error>?
    private var webSession: ASWebAuthenticationSession?
    private let anchor = AnchorProvider()

    let api = SpotifyAPI(token: { force in try await SpotifyAuth.shared.accessToken(forceRefresh: force) })

    init() {
        tokens = Keychain.read(Self.tokenAccount).flatMap { try? JSONDecoder().decode(SpotifyTokens.self, from: Data($0.utf8)) }
    }

    var clientID: String {
        (UserDefaults.standard.string(forKey: Self.clientIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// When the next forced sign-in is due.
    var expiresAt: Date? { tokens.map { $0.authorizedAt.addingTimeInterval(182 * 86400) } }

    // MARK: Sign in

    func signIn() async throws {
        let clientID = clientID
        guard !clientID.isEmpty else { throw SpotifyError.signInFailed("enter your Client ID first.") }
        let verifier = Self.randomString(64)
        let state = Self.randomString(16)
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
        ]
        let authorizeURL = components.url!

        let server = LoopbackServer(port: Self.port, redirectTo: "shelf://spotify/signed-in")
        defer {
            server.stop()
            webSession = nil
        }
        let once = ResumeOnce<String>()
        let target: String = try await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            server.start(
                onCallback: { once.resume(.success($0)) },
                onFailure: { once.resume(.failure(SpotifyError.signInFailed("couldn't listen on port \(Self.port): \($0.localizedDescription)"))) }
            )
            let session = ASWebAuthenticationSession(url: authorizeURL, callback: .customScheme("shelf")) { _, error in
                // Normal finish: the server already has the code. An error here means the sheet was closed first.
                if let error { once.resume(.failure(error)) }
            }
            session.presentationContextProvider = anchor
            webSession = session
            if !session.start() { once.resume(.failure(SpotifyError.signInFailed("the login sheet didn't open."))) }
        }
        webSession?.cancel()

        let query = URLComponents(string: "http://127.0.0.1" + target)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        guard value("state") == state else { throw SpotifyError.signInFailed("the reply didn't match this sign-in.") }
        if let error = value("error") { throw SpotifyError.signInFailed(error == "access_denied" ? "access wasn't allowed." : error) }
        guard let code = value("code") else { throw SpotifyError.signInFailed("Spotify sent no code.") }

        let response = try await Self.tokenRequest([
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
            "client_id": clientID, "code_verifier": verifier,
        ])
        guard let refresh = response.refresh_token else { throw SpotifyError.signInFailed("Spotify sent no refresh token.") }
        store(SpotifyTokens(access: response.access_token, refresh: refresh, expires: response.expiry, authorizedAt: .now))
    }

    func signOut() {
        tokens = nil
        Keychain.delete(Self.tokenAccount)
    }

    // MARK: Tokens

    func accessToken(forceRefresh: Bool) async throws -> String {
        guard let tokens else { throw SpotifyError.notSignedIn }
        if !forceRefresh, tokens.expires > .now.addingTimeInterval(60) { return tokens.access }
        if let refreshTask { return try await refreshTask.value.access }

        let clientID = clientID
        let task = Task { () throws -> SpotifyTokens in
            let response = try await Self.tokenRequest(["grant_type": "refresh_token", "refresh_token": tokens.refresh, "client_id": clientID])
            // PKCE refresh tokens rotate: keep the new one when Spotify sends it.
            return SpotifyTokens(access: response.access_token, refresh: response.refresh_token ?? tokens.refresh,
                                 expires: response.expiry, authorizedAt: tokens.authorizedAt)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            store(fresh)
            return fresh.access
        } catch SpotifyError.http(400, _, "invalid_grant") {
            signOut()  // expired (6 months) or revoked: only signing in again helps
            throw SpotifyError.notSignedIn
        }
    }

    private func store(_ tokens: SpotifyTokens) {
        self.tokens = tokens
        if let data = try? JSONEncoder().encode(tokens) {
            Keychain.write(String(decoding: data, as: UTF8.self), for: Self.tokenAccount)
        }
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        var expiry: Date { .now.addingTimeInterval(TimeInterval(expires_in)) }
    }

    nonisolated private static func tokenRequest(_ form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        // Only a 429 is retried: if a refresh reached Spotify but the answer got lost, the old refresh token is already
        // used up, and sending it again would get invalid_grant, which signs you out.
        let response = try await HTTPClient().send(request, retry: .postSafe)
        guard response.status == 200 else {
            struct OAuthError: Decodable { let error: String?; let error_description: String? }
            let body = try? response.decode(OAuthError.self)
            throw SpotifyError.http(
                status: response.status, message: body?.error_description ?? body?.error ?? "token request failed", reason: body?.error
            )
        }
        return try response.decode(TokenResponse.self)
    }

    // MARK: PKCE

    nonisolated static func randomString(_ length: Int) -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in characters.randomElement(using: &generator)! })
    }

    nonisolated static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class AnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return window }
            return UIWindow(windowScene: scenes.first!)
        }
    }
}

/// Resumes a continuation exactly once, whichever of several callbacks comes first.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?

    func set(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        guard let continuation else {
            if early == nil { early = result }
            lock.unlock()
            return
        }
        self.continuation = nil
        early = result  // marks it used
        lock.unlock()
        continuation.resume(with: result)
    }
}

/// A one-request HTTP server on the loopback interface, for the OAuth redirect.
final class LoopbackServer: @unchecked Sendable {
    private let port: UInt16
    private let redirect: String
    private let queue = DispatchQueue(label: "spotify.loopback")
    private var listener: NWListener?

    init(port: UInt16, redirectTo redirect: String) {
        self.port = port
        self.redirect = redirect
    }

    /// `onCallback` gets the request target, e.g. `/callback?code=…&state=…`.
    func start(onCallback: @escaping @Sendable (String) -> Void, onFailure: @escaping @Sendable (Error) -> Void) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        } catch {
            onFailure(error)
            return
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { onFailure(error) }
        }
        listener.newConnectionHandler = { [redirect, queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let head = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let parts = head.split(separator: "\r\n").first?.split(separator: " ") ?? []
                let target = parts.count >= 2 ? String(parts[1]) : ""
                let isCallback = target.hasPrefix("/callback")
                let page = "<html><body style=\"font:17px -apple-system;text-align:center;padding-top:40px\">Signed in. You can go back to Shelf.</body></html>"
                let response = isCallback
                    ? "HTTP/1.1 302 Found\r\nLocation: \(redirect)\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
                    : "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                    if isCallback { onCallback(target) }
                })
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
