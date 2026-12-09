import Photos

enum PhotoSaver {
    static func save(video: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "ClipForge", code: 10, userInfo: [NSLocalizedDescriptionKey:
                "ClipForge can't add to your photos. Allow it in Settings › Privacy & Security › Photos."])
        }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: video)
        }
    }
}
