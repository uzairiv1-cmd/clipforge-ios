import SwiftUI

enum Theme {
    static let accent = Color(red: 1.0, green: 0.82, blue: 0.25)
    static let accentInk = Color(red: 0.1, green: 0.08, blue: 0)
    static let panel = Color(white: 0.11)
    static let muted = Color(white: 0.6)
}

struct ScoreBadge: View {
    let score: Int
    var body: some View {
        Text("\(score)")
            .font(.caption.weight(.heavy))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(Theme.accentInk)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(Theme.accentInk)
    }
}

/// Loads a JPEG from disk (thumbnails), without blocking the UI.
struct FileImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.panel)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.title).foregroundStyle(Theme.muted)
            }
        }
        .clipped()
        .task(id: url) {
            let u = url
            image = await Task.detached { UIImage(contentsOfFile: u.path) }.value
        }
    }
}

/// Copies the title and hashtags, ready to paste into TikTok's (or Instagram's) caption box. TikTok drafts
/// arrive without text, and the share sheet doesn't pass a caption to TikTok.
struct CopyCaptionButton: View {
    let caption: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = caption
            copied = true
            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
        } label: {
            Label(copied ? "Copied: paste it in TikTok's caption box" : "Copy caption and hashtags",
                  systemImage: copied ? "checkmark" : "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}
