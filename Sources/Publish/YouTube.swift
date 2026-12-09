import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import UIKit

enum YouTubeError: LocalizedError {
    case noClientID, notSignedIn, cancelled, server(String)

    var errorDescription: String? {
        switch self {
        case .noClientID: return "Add your Google OAuth client ID (iOS type) in Settings first."
        case .notSignedIn: return "Connect your YouTube account in Settings first."
        case .cancelled: return "Sign-in was cancelled."
        case .server(let m): return m
        }
    }
}

/// Uploads clips to YouTube with the YouTube Data API. Sign-in uses Google OAuth for iOS apps
/// (PKCE, no client secret). The client ID comes from your own Google Cloud project.
@MainActor
@Observable
final class YouTube: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = YouTube()

    var clientID: String {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "yt.clientID") }
    }
    private(set) var channelName: String? = UserDefaults.standard.string(forKey: "yt.channel")
    private(set) var isConnected: Bool = Keychain.get("yt.refresh") != nil

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var authSession: ASWebAuthenticationSession?

    override init() {
        clientID = UserDefaults.standard.string(forKey: "yt.clientID") ?? ""
        super.init()
    }

    /// com.googleusercontent.apps.<id> — Google's redirect scheme for iOS clients.
    private var scheme: String? {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        let prefix = id.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        return "com.googleusercontent.apps.\(prefix)"
    }

    private var redirectURI: String { "\(scheme ?? ""):/oauth2redirect" }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    // MARK: sign-in

    func connect() async throws {
        guard let scheme else { throw YouTubeError.noClientID }
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: clientID.trimmingCharacters(in: .whitespacesAndNewlines)),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "https://www.googleapis.com/auth/youtube.upload https://www.googleapis.com/auth/youtube.readonly"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: comps.url!, callbackURLScheme: scheme) { url, error in
                if let url { cont.resume(returning: url) } else {
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    cont.resume(throwing: cancelled ? YouTubeError.cancelled : (error ?? YouTubeError.cancelled))
                }
            }
            session.presentationContextProvider = self
            authSession = session
            session.start()
        }
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw YouTubeError.server("Google didn't return a sign-in code.")
        }
        let tokens = try await tokenRequest([
            "client_id": clientID.trimmingCharacters(in: .whitespacesAndNewlines), "code": code, "code_verifier": verifier,
            "grant_type": "authorization_code", "redirect_uri": redirectURI,
        ])
        guard let refresh = tokens["refresh_token"] as? String else {
            throw YouTubeError.server("Google didn't return a refresh token.")
        }
        Keychain.set(refresh, for: "yt.refresh")
        isConnected = true
        store(tokens)
        channelName = try? await fetchChannelName()
        UserDefaults.standard.set(channelName, forKey: "yt.channel")
    }

    func disconnect() {
        Keychain.set(nil, for: "yt.refresh")
        isConnected = false
        accessToken = nil
        channelName = nil
        UserDefaults.standard.removeObject(forKey: "yt.channel")
    }

    private func store(_ tokens: [String: Any]) {
        accessToken = tokens["access_token"] as? String
        let expires = (tokens["expires_in"] as? Double) ?? Double(tokens["expires_in"] as? Int ?? 3600)
        accessExpiry = Date().addingTimeInterval(expires - 60)
    }

    private func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw YouTubeError.server("Google sign-in failed: \(json["error_description"] ?? json["error"] ?? "unknown error")")
        }
        return json
    }

    private func token() async throws -> String {
        if let accessToken, Date() < accessExpiry { return accessToken }
        guard let refresh = Keychain.get("yt.refresh") else { throw YouTubeError.notSignedIn }
        let tokens = try await tokenRequest([
            "client_id": clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            "refresh_token": refresh, "grant_type": "refresh_token",
        ])
        store(tokens)
        guard let accessToken else { throw YouTubeError.notSignedIn }
        return accessToken
    }

    private func fetchChannelName() async throws -> String? {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true")!)
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let items = json?["items"] as? [[String: Any]]
        return (items?.first?["snippet"] as? [String: Any])?["title"] as? String
    }

    // MARK: upload

    /// Returns the Shorts URL.
    func upload(video: URL, title: String, description: String, tags: [String], privacy: String) async throws -> String {
        let auth = "Bearer \(try await token())"
        let size = (try FileManager.default.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.intValue ?? 0
        var desc = description
        if !(title + desc).lowercased().contains("#shorts") { desc += (desc.isEmpty ? "" : "\n\n") + "#Shorts" }
        let meta: [String: Any] = [
            "snippet": [
                "title": String(title.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "").prefix(100)),
                "description": String(desc.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "").prefix(5000)),
                "tags": Array(tags.prefix(30)),
                "categoryId": "22",
            ],
            "status": ["privacyStatus": privacy, "selfDeclaredMadeForKids": false],
        ]
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status")!)
        start.httpMethod = "POST"
        start.setValue(auth, forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("video/mp4", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: meta)
        let (startData, startResp) = try await URLSession.shared.data(for: start)
        guard let http = startResp as? HTTPURLResponse, http.statusCode == 200,
              let location = http.value(forHTTPHeaderField: "Location"), let uploadURL = URL(string: location) else {
            throw YouTubeError.server("YouTube refused the upload: \(Self.apiMessage(startData))")
        }
        var put = URLRequest(url: uploadURL)
        put.httpMethod = "PUT"
        put.setValue(auth, forHTTPHeaderField: "Authorization")
        put.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await URLSession.shared.upload(for: put, fromFile: video)
        guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = json["id"] as? String else {
            throw YouTubeError.server("YouTube upload failed: \(Self.apiMessage(data))")
        }
        return "https://youtube.com/shorts/\(id)"
    }

    private static func apiMessage(_ data: Data) -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return ((json?["error"] as? [String: Any])?["message"] as? String) ?? String(data: data.prefix(300), encoding: .utf8) ?? "unknown error"
    }

    private static func randomURLSafe(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
