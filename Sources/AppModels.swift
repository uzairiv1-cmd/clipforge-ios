import Foundation

struct ProjectSettings: Codable, Hashable {
    var numClips = 5
    var minLength: Double = 20
    var maxLength: Double = 60
    var mode: ReframeMode = .auto
    var captions = true
    var useAI = true
    var focus = ""
    var language = ""      // empty = the phone's language
}

enum ProjectStatus: String, Codable {
    case queued, processing, done, failed
}

struct Clip: Codable, Hashable, Identifiable {
    var id = UUID()
    var number: Int
    var start: Double
    var end: Double
    var title: String
    var hook: String
    var reason: String
    var score: Int
    var hashtags: [String]
    var file: String          // relative to the project folder
    var thumbnail: String
    var reframe: String
    var text: String
    var youtubeURL: String?
    var subtitles: String?    // .srt, relative to the project folder

    var duration: Double { end - start }

    var hashtagLine: String {
        hashtags.map { $0.hasPrefix("#") ? $0 : "#" + $0 }.joined(separator: " ")
    }

    var postCaption: String {
        [title, hashtagLine].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct Project: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var created = Date()
    var sourceFile: String    // file name inside the project folder
    var settings: ProjectSettings
    var status: ProjectStatus = .queued
    var progress: Double = 0
    var message = "Waiting"
    var error: String?
    var method: String?       // "Apple Intelligence" or "offline scorer"
    var duration: Double = 0
    var clips: [Clip] = []
}
