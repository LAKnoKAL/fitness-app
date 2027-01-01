import ImageIO
import Observation
import TrackerInbox
import UIKit
import UniformTypeIdentifiers

@Observable
final class ShareModel {
    enum Phase: Equatable { case loading, ready, saving, saved, failed(String) }

    private(set) var phase = Phase.loading
    private(set) var pictures: [Data] = []
    /// Small copies for the screen. Ten decoded photos would be more than iOS lets an extension use.
    private(set) var thumbnails: [UIImage] = []
    private(set) var skipped = 0
    /// Why the last attempt to save failed. Words and pictures are still there, so it can be tried again.
    private(set) var problem: String?
    var note = ""
    /// More words than the diary keeps. The rest is cut off, and the person has to know.
    var isTooLong: Bool { note.count > SharedInbox.Limits.textLength }

    var canSave: Bool { phase == .ready && (!pictures.isEmpty || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }

    /// One at a time: a share extension is stopped when it uses too much memory.
    func load(_ providers: [NSItemProvider]) async {
        var texts: [String] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                guard pictures.count < SharedInbox.Limits.pictures else {
                    skipped += 1
                    continue
                }
                if let picture = await Self.picture(from: provider), let thumbnail = Self.thumbnail(of: picture) {
                    pictures.append(picture)
                    thumbnails.append(thumbnail)
                } else {
                    skipped += 1
                }
            } else if provider.canLoadObject(ofClass: NSString.self), let text = await Self.text(from: provider) {
                texts.append(text)
            }
        }
        note = texts.joined(separator: "\n")
        phase = pictures.isEmpty && note.isEmpty ? .failed(ShareText.tr("share.nothing")) : .ready
    }

    func save() async {
        guard canSave else { return }
        problem = nil
        phase = .saving
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String,
              let inbox = SharedInbox(appGroup: group) else {
            phase = .failed(ShareText.tr("share.noAccess"))
            return
        }
        do {
            try inbox.save(text: note, pictures: pictures, at: .now)
            phase = .saved
        } catch CocoaError.fileWriteOutOfSpace {
            problem = ShareText.tr("share.diskFull")
            phase = .ready
        } catch {
            problem = ShareText.tr("share.notSaved")
            phase = .ready
        }
    }

    private static func thumbnail(of picture: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(picture as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map(UIImage.init)
    }

    // MARK: Reading what was shared

    private static func picture(from provider: NSItemProvider) async -> Data? {
        if let picture = await fromFile(provider) { return picture }
        // Some apps hand over data without a file, for example a screenshot that was never saved.
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: .image) { data, _ in
                continuation.resume(returning: data.flatMap { ImagePreparation.upright($0) })
            }
        }
    }

    private static func fromFile(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            // The file exists only until this closure returns, so it is prepared right here.
            _ = provider.loadFileRepresentation(for: .image) { url, _, _ in
                continuation.resume(returning: url.flatMap { ImagePreparation.upright(contentsOf: $0) })
            }
        }
    }

    private static func text(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map(String.init))
            }
        }
    }
}

/// Text in the language chosen in the app, which the app mirrors to the shared group.
enum ShareText {
    private static var bundle = Bundle.main

    static func useAppLanguage() {
        let language = SharedChoices.language ?? "uk"
        bundle = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }

    static func tr(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: "Share") }
}
