import SwiftUI

struct SettingsView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("language") private var language = ""
    @State private var languages: [Locale] = []
    @State private var youtube = YouTube.shared
    @State private var ytBusy = false
    @State private var ytError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Spoken language", selection: $language) {
                        Text("Same as iPhone").tag("")
                        ForEach(languages, id: \.identifier) { l in
                            Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier)
                        }
                    }
                } header: {
                    Text("Transcription")
                } footer: {
                    Text("Speech is turned into text on your iPhone. The first time you use a language, iOS downloads its speech model (internet needed once).")
                }

                Section("Apple Intelligence") {
                    Text(AIReviewer.status).font(.subheadline)
                }

                Section {
                    if youtube.isConnected {
                        LabeledContent("Connected", value: youtube.channelName ?? "YouTube")
                        Button("Disconnect", role: .destructive) { youtube.disconnect() }
                    } else {
                        TextField("OAuth client ID (iOS)", text: $youtube.clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())
                        Button {
                            Task { await connect() }
                        } label: {
                            HStack { if ytBusy { ProgressView() }; Text("Connect YouTube") }
                        }
                        .disabled(ytBusy || youtube.clientID.isEmpty)
                    }
                } header: {
                    Text("YouTube direct upload")
                } footer: {
                    if let ytError { Text(ytError).foregroundStyle(.red) }
                    else {
                        Text("Optional. Without it, use Share to post through the YouTube or TikTok app. Setup steps are in the README.")
                    }
                }

                Section("Storage") {
                    LabeledContent("Projects", value: "\(store.projects.count)")
                    LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: store.storageUsed, countStyle: .file))
                }

                Section {
                    Text("ClipForge works entirely on this iPhone: your videos are not uploaded anywhere unless you share or upload a clip.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { languages = await Transcriber.supportedLanguages() }
        }
    }

    private func connect() async {
        ytBusy = true
        ytError = nil
        defer { ytBusy = false }
        do {
            try await youtube.connect()
        } catch YouTubeError.cancelled {
        } catch {
            ytError = error.localizedDescription
        }
    }
}
