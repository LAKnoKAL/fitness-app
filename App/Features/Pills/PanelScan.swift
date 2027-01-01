import AVFoundation
import PhotosUI
import SwiftUI
import TrackerAdapters
import TrackerDomain

/// Reads the ingredients of a supplement from a photo, on this phone. The photo is gone once it is read, and what it
/// said goes into the form to be checked there.
struct PanelScanButton: View {
    /// With the number of photos that could not be looked at.
    let onRead: (SupplementLabel, Int) -> Void
    @State private var isChoosing = false
    @State private var isTakingPhoto = false
    @State private var isPicking = false
    @State private var isCameraDenied = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var isReading = false
    @State private var failure: String?

    /// Sides of one bottle.
    private static let limit = 4
    private var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        Button { if hasCamera { isChoosing = true } else { isPicking = true } } label: {
            Label {
                Text(tr(isReading ? "panel.scan.reading" : "panel.scan"))
            } icon: {
                if isReading { ProgressView() } else { Image(systemName: "camera").accessibilityHidden(true) }
            }
        }
        .rowActionStyle()
        .disabled(isReading)
        .accessibilityIdentifier("panel.scan")
        .confirmationDialog(tr("panel.scan"), isPresented: $isChoosing) {
            Button(tr("picture.take")) { Task { await openCamera() } }
            Button(tr("picture.choose")) { isPicking = true }
        }
        .fullScreenCover(isPresented: $isTakingPhoto) {
            LabelCamera { photo in Task { await read([photo]) } }.ignoresSafeArea()
        }
        .photosPicker(isPresented: $isPicking, selection: $picked, maxSelectionCount: Self.limit, selectionBehavior: .ordered, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await load(items) }
        }
        .alert(tr("camera.denied"), isPresented: $isCameraDenied) {
            Button(tr("common.openSettings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(tr("camera.deniedHint"))
        }
        if let failure { Notice(.caution, failure).accessibilityIdentifier("panel.scan.failure") }
    }

    /// Asked for only now, when the person wants to take a photo.
    private func openCamera() async {
        if await AVCaptureDevice.requestAccess(for: .video) { isTakingPhoto = true } else { isCameraDenied = true }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        isReading = true
        var photos: [Data?] = []
        for item in items { photos.append(try? await item.loadTransferable(type: Data.self)) }
        await read(photos)
    }

    private func read(_ photos: [Data?]) async {
        isReading = true
        failure = nil
        defer { isReading = false }
        let (label, missing) = await SupplementLabel.read(photos)
        if let label { return onRead(label, missing) }
        // Nobody can say what a photo shows that was never seen.
        failure = missing > 0 ? tr("picture.missing", missing) + ". " + tr("picture.missingHint") : tr("panel.scan.nothing")
    }
}

extension SupplementLabel {
    /// Reads sides of one bottle, `nil` for a photo that did not load, and counts those that could not be looked at.
    static func read(_ photos: [Data?]) async -> (label: SupplementLabel?, missing: Int) {
        var pages: [RecognizedImage] = []
        for (index, photo) in photos.enumerated() {
            guard let photo, let picture = await Picture.prepared(photo),
                  let page = try? await VisionRecognizer().recognize(picture, id: "img-\(index + 1)") else { continue }
            pages.append(page)
        }
        return (SupplementLabel(pages), photos.count - pages.count)
    }
}

/// The system camera. The photo comes straight here and is never saved to the photo library.
private struct LabelCamera: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPhoto: (Data) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: LabelCamera
        init(_ parent: LabelCamera) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let photo = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) { parent.onPhoto(photo) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// Stands in the conversation in place of a food when its label counts in capsules or tablets. In Pills the vitamins
/// count once, on the day they are taken.
struct SupplementLabelBlock: View {
    @Environment(AppModel.self) private var app
    let draft: ProductDraft
    /// Name of the product, once it is stored.
    let onSaved: (String) -> Void
    @State private var isAdding = false
    @State private var saved: String?

    private var ingredients: [NutrientID] { draft.panel?.lines.map(\.nutrient) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // With several bottles in one message, this one is done and the others are not.
            if let saved, !isAdding {
                Notice(.info, tr("operation.saveProduct") + ": " + saved).accessibilityIdentifier("panel.supplement.added")
            } else {
                EmptyNote(tr("panel.supplement"), hint: tr("panel.supplement.hint")) {
                    // Two bottles in one message are told apart by what is in them.
                    LabelRow(
                        name: draft.name.isEmpty ? tr("panel.title") : draft.name, value: tr("panel.count", ingredients.count),
                        detail: ingredients.map { app.display.name($0).lowercasedFirst }.joined(separator: ", ").capitalizedFirst
                    )
                    .accessibilityIdentifier("panel.supplement.read")
                    Button(tr("panel.supplement.add")) { isAdding = true }
                        .secondaryActionStyle()
                        .accessibilityIdentifier("panel.supplement.add")
                }
            }
        }
        .sheet(isPresented: $isAdding, onDismiss: { if let saved { onSaved(saved) } }) {
            ProductEditorSheet(draft: draft) { saved = $0 }.labelStyles()
        }
    }
}
