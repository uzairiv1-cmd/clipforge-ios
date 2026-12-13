import Foundation
import Observation

// What the PC's ClipForge sends (see desktop/clipforge/server.py).

struct PCJob: Codable, Identifiable, Hashable {
    let id: String
    let label: String
    let status: String          // queued | running | done | error
    let progress: Double
    let message: String
    let created: Double

    var isBusy: Bool { status == "queued" || status == "running" }
}

struct PCClip: Codable, Hashable {
    let title: String
    let file: String
    let thumbnail: String?
    let subtitles: String?
    let score: Double?
    let duration: Double?
    let hook: String?
    let hashtags: [String]?

    /// Title, then the hashtags on their own line: what goes in TikTok's caption box.
    var caption: String {
        let tags = (hashtags ?? []).map { $0.hasPrefix("#") ? $0 : "#" + $0 }.joined(separator: " ")
        return [title, tags].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct PCResult: Codable, Hashable {
    let clips: [PCClip]
    let transcript: String?
    let subtitles: String?
}

struct PCJobDetail: Codable {
    let id: String
    let label: String
    let status: String
    let progress: Double
    let message: String
    let result: PCResult?
    let error: String?
}

/// The connection to ClipForge on the user's PC, over the home Wi-Fi, or in the free cloud (the Colab notebook),
/// over the internet. The home PC is remembered while the cloud is in use, so switching back is one tap.
@MainActor @Observable
final class PCLink {
    static let shared = PCLink()

    enum State: Equatable { case notPaired, checking, connected, unreachable(String) }

    private(set) var pair: PairLink?
    private(set) var state: State = .notPaired
    private(set) var jobs: [PCJob] = []
    /// Set to open the PC tab (after pairing, or after sending a link to the PC).
    var openPCTab = false

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 12
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    /// For sending whole videos.
    private let uploads: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 3 * 3600
        return URLSession(configuration: c)
    }()

    /// The Colab notebook that runs ClipForge in the cloud for the iPhone.
    static let cloudNotebook = URL(string: "https://colab.research.google.com/github/uzairiv1-cmd/clipforge-ios/blob/main/desktop/ClipForge_Cloud_iPhone.ipynb")!
    /// Videos sent from the iPhone to the cloud go through Cloudflare, which takes up to 100 MB per upload.
    static let cloudUploadLimit: Int64 = 100_000_000

    init() {
        if let host = UserDefaults.standard.string(forKey: "pc.host"), let token = Keychain.get("pc.token") {
            pair = PairLink(host: host, token: token, name: UserDefaults.standard.string(forKey: "pc.name") ?? "PC")
            state = .checking
        }
    }

    var isPaired: Bool { pair != nil }
    var isCloud: Bool { pair?.isCloud ?? false }
    var name: String { pair?.name ?? "PC" }

    /// The PC on the Wi-Fi, remembered while the cloud is connected.
    var homePC: PairLink? {
        guard let host = UserDefaults.standard.string(forKey: "pc.home.host"), let token = Keychain.get("pc.home.token") else { return nil }
        return PairLink(host: host, token: token, name: UserDefaults.standard.string(forKey: "pc.home.name") ?? "PC")
    }

    func useHomePC() async {
        if let homePC { await use(homePC) }
    }

    // MARK: Pairing

    /// Saves the pairing and checks the PC answers. Returns an error message, or nil when connected.
    @discardableResult
    func use(_ link: PairLink) async -> String? {
        let old = pair
        pair = link
        state = .checking
        do {
            let hello: [String: AnyCodable] = try await get("/api/hello")
            if let n = hello["name"]?.string, !n.isEmpty { pair?.name = n }
            save()
            state = .connected
            openPCTab = true
            await refresh()
            return nil
        } catch let problem as Problem {
            // The PC answered but refused (an old code): keep the previous pairing.
            pair = old
            state = old == nil ? .notPaired : .unreachable(problem.message)
            return problem.message
        } catch {
            // Not reachable right now (often the first time, while iOS asks about the local network):
            // keep the new pairing and let the user try again.
            save()
            let message = Self.explain(error)
            state = .unreachable(message)
            openPCTab = true
            return message
        }
    }

    /// Disconnects. Leaving the cloud keeps the home PC remembered; disconnecting the PC forgets it.
    func forget() {
        if pair?.isCloud == false || pair == nil {
            UserDefaults.standard.removeObject(forKey: "pc.home.host")
            UserDefaults.standard.removeObject(forKey: "pc.home.name")
            Keychain.set(nil, for: "pc.home.token")
        }
        pair = nil
        jobs = []
        state = .notPaired
        UserDefaults.standard.removeObject(forKey: "pc.host")
        UserDefaults.standard.removeObject(forKey: "pc.name")
        Keychain.set(nil, for: "pc.token")
    }

    private func save() {
        guard let pair else { return }
        UserDefaults.standard.set(pair.host, forKey: "pc.host")
        UserDefaults.standard.set(pair.name, forKey: "pc.name")
        Keychain.set(pair.token, for: "pc.token")
        if !pair.isCloud {
            UserDefaults.standard.set(pair.host, forKey: "pc.home.host")
            UserDefaults.standard.set(pair.name, forKey: "pc.home.name")
            Keychain.set(pair.token, for: "pc.home.token")
        }
    }

    // MARK: Projects

    func refresh() async {
        guard pair != nil else { return }
        do {
            jobs = try await get("/api/jobs")
            state = .connected
        } catch {
            state = .unreachable(Self.explain(error))
        }
    }

    func job(_ id: String) async throws -> PCJobDetail {
        try await get("/api/jobs/\(id)")
    }

    /// Asks the PC (or the cloud) to download a video from a link (YouTube and others) and make clips from it.
    func makeClips(link: String, settings: ProjectSettings, look: PCLook = PCLook()) async throws -> PCJob {
        guard let pair else { throw Problem("Connect your PC first.") }
        let boundary = "ClipForge-\(UUID().uuidString)"
        var req = jobRequest(pair, boundary: boundary)
        var body = Data()
        for (name, value) in Self.fields(url: link.trimmingCharacters(in: .whitespacesAndNewlines), settings: settings, look: look) {
            body.append(Self.part(name, value, boundary: boundary))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        req.httpBody = body
        req.timeoutInterval = 20
        let job: PCJob = try await send(req)
        await refresh()
        return job
    }

    /// Sends a video from this iPhone to the PC (or the cloud) and makes clips from it.
    func makeClips(video: URL, settings: ProjectSettings, look: PCLook = PCLook(),
                   progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> PCJob {
        guard let pair else { throw Problem("Connect your PC first.") }
        let size = (try? FileManager.default.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.int64Value ?? 0
        if pair.isCloud, size > Self.cloudUploadLimit {
            throw Problem("This video is \(size / 1_000_000) MB. The cloud takes videos up to 100 MB from the iPhone. "
                          + "Paste its link instead, or trim it in Photos first.")
        }
        let boundary = "ClipForge-\(UUID().uuidString)"
        var req = jobRequest(pair, boundary: boundary)
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).multipart")
        defer { try? FileManager.default.removeItem(at: body) }
        let fields = Self.fields(url: "", settings: settings, look: look)
        try await Task.detached { try Self.writeMultipart(to: body, video: video, fields: fields, boundary: boundary) }.value
        req.timeoutInterval = 120
        let delegate = UploadProgress(progress)
        let (data, response) = try await uploads.upload(for: req, fromFile: body, delegate: delegate)
        try Self.check(response, data: data)
        let job = try JSONDecoder().decode(PCJob.self, from: data)
        await refresh()
        return job
    }

    private func jobRequest(_ pair: PairLink, boundary: String) -> URLRequest {
        var req = URLRequest(url: pair.baseURL.appending(path: "api/jobs"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(pair.token)", forHTTPHeaderField: "Authorization")
        return req
    }

    private static func fields(url: String, settings: ProjectSettings, look: PCLook) -> [(String, String)] {
        [
            ("url", url),
            ("num_clips", "\(settings.numClips)"),
            ("min_len", "\(Int(settings.minLength))"),
            ("max_len", "\(Int(settings.maxLength))"),
            ("mode", settings.mode.rawValue),
            ("captions", settings.captions ? "true" : "false"),
            ("instructions", settings.focus),
            ("look", look.json),
        ]
    }

    nonisolated private static func part(_ name: String, _ value: String, boundary: String) -> Data {
        Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
    }

    /// The form with the video in it, written to a file a piece at a time (videos can be large).
    nonisolated private static func writeMultipart(to dest: URL, video: URL, fields: [(String, String)], boundary: String) throws {
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }
        for (name, value) in fields { try out.write(contentsOf: part(name, value, boundary: boundary)) }
        let filename = video.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        try out.write(contentsOf: Data(("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n"
                                        + "Content-Type: video/mp4\r\n\r\n").utf8))
        let input = try FileHandle(forReadingFrom: video)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
        try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    /// A still of the look, drawn by the PC with the same renderer as the clips.
    func preview(_ look: PCLook) async throws -> Data {
        guard let pair else { throw Problem("Connect your PC first.") }
        var req = URLRequest(url: pair.baseURL.appending(path: "api/preview"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(pair.token)", forHTTPHeaderField: "Authorization")
        req.httpBody = Data("{\"look\": \(look.json)}".utf8)
        let (data, response) = try await session.data(for: req)
        try Self.check(response, data: data)
        return data
    }

    func delete(_ id: String) async throws {
        guard let pair else { return }
        var req = URLRequest(url: pair.baseURL.appending(path: "api/jobs/\(id)"))
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(pair.token)", forHTTPHeaderField: "Authorization")
        let _: [String: AnyCodable] = try await send(req)
        jobs.removeAll { $0.id == id }
    }

    /// A file of a project on the PC (clips, thumbnails, subtitles). The code goes in the address so the video
    /// player and image loader can use it directly.
    func fileURL(job: String, path: String) -> URL? {
        guard let pair else { return nil }
        var comps = URLComponents(url: pair.baseURL.appending(path: "files/\(job)/\(path)"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "token", value: pair.token)]
        return comps?.url
    }

    /// Copies a file from the PC to the iPhone (for Save to Photos and Share).
    func download(job: String, path: String) async throws -> URL {
        guard let url = fileURL(job: job, path: path) else { throw Problem("Connect your PC first.") }
        let (tmp, response) = try await session.download(from: url)
        try Self.check(response, data: nil)
        let name = (path as NSString).lastPathComponent
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("pc-\(job)-\(name)")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    // MARK: Networking

    private func get<T: Decodable>(_ path: String) async throws -> T {
        guard let pair else { throw Problem("Connect your PC first.") }
        var req = URLRequest(url: pair.baseURL.appending(path: String(path.dropFirst())))
        req.setValue("Bearer \(pair.token)", forHTTPHeaderField: "Authorization")
        return try await send(req)
    }

    private func send<T: Decodable>(_ req: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: req)
        try Self.check(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func check(_ response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let detail = data.flatMap { try? JSONDecoder().decode([String: AnyCodable].self, from: $0) }?["detail"]?.string
            if http.statusCode == 413 { throw Problem("This video is too big to send. Paste its link instead, or trim it in Photos first.") }
            if detail == nil, [502, 503, 530].contains(http.statusCode), shared.isCloud {
                throw Problem("The cloud has stopped. Open the cloud notebook, run it again and scan the new code.")
            }
            throw Problem(detail ?? "The PC answered with error \(http.statusCode).")
        }
    }

    static func explain(_ error: Error) -> String {
        if let p = error as? Problem { return p.message }
        if let u = error as? URLError, shared.isCloud {
            if u.code == .notConnectedToInternet { return "This iPhone isn't connected to the internet." }
            let unreachable: [URLError.Code] = [.timedOut, .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .badServerResponse]
            if unreachable.contains(u.code) {
                return "Can't reach the cloud. It stops when the Colab page is closed or after a few hours: "
                    + "open the cloud notebook, run it again and scan the new code."
            }
        }
        if let u = error as? URLError {
            switch u.code {
            case .timedOut, .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .notConnectedToInternet:
                return "Can't reach your PC. Check that ClipForge is running on it, that both are on the same Wi-Fi, "
                    + "and that iPhone may use the local network (Settings › Privacy & Security › Local Network › ClipForge)."
            default: break
            }
        }
        return error.localizedDescription
    }

    struct Problem: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

/// Reports how much of a video has been sent.
final class UploadProgress: NSObject, URLSessionTaskDelegate, Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { report(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
}

/// Just enough JSON to read a field or two from an answer.
struct AnyCodable: Codable {
    let value: Any?
    var string: String? { value as? String }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let b = try? c.decode(Bool.self) { value = b }
        else if let d = try? c.decode(Double.self) { value = d }
        else { value = nil }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encodeNil()
    }
}

/// Style and format for clips made on the PC (see desktop/clipforge/captions.py). Only the choices
/// shown on the iPhone; the PC's ready-made style fills in the rest.
struct PCLook: Codable, Equatable {
    static let presets: [(id: String, name: String, highlight: String)] = [
        ("bold", "Bold yellow", "#FFE500"), ("boxed", "Boxed word", "#FFE500"), ("neon", "Neon green", "#39FF14"),
        ("fire", "One word, red", "#FF3B30"), ("clean", "Clean blue", "#7FD1FF"), ("minimal", "Minimal", "#FFE500"),
        ("comic", "Comic pink", "#FF5CF4"),
    ]
    static let aspects: [(id: String, name: String)] = [
        ("9:16", "9:16 Shorts, TikTok, Reels"), ("4:5", "4:5 Instagram feed"), ("1:1", "1:1 Square"), ("16:9", "16:9 Widescreen"),
    ]
    static let positions: [(id: String, name: String)] = [
        ("top", "Top"), ("upper", "Upper third"), ("middle", "Middle"), ("lower", "Lower third"), ("bottom", "Bottom"),
    ]

    var preset = "bold"
    var highlight: String?          // nil: the style's own colour
    var position: String?           // nil: the style's own position
    var aspect = "9:16"
    var hookTitle = false
    var progressBar = false

    var json: String {
        var d: [String: Any] = ["preset": preset, "aspect": aspect, "hook_title": hookTitle, "progress_bar": progressBar]
        if let highlight { d["highlight"] = highlight; d["bar_color"] = highlight }
        if let position { d["position"] = position }
        let data = (try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    var highlightOrDefault: String {
        highlight ?? Self.presets.first { $0.id == preset }?.highlight ?? "#FFE500"
    }

    /// Remembered between uses.
    static var saved: PCLook {
        get {
            guard let data = UserDefaults.standard.data(forKey: "pc.look"),
                  let look = try? JSONDecoder().decode(PCLook.self, from: data) else { return PCLook() }
            return look
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "pc.look") }
    }
}
