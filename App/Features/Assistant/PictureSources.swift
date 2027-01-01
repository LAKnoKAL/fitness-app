import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Ways to add a picture. Each one is a deliberate act: nothing looks at the photo library by itself.
struct PictureSources: View {
    enum Layout { case rows, menu }

    let layout: Layout
    /// How many more fit into one message.
    let room: Int
    let onPictures: @MainActor ([Data]) -> Void
    let onText: @MainActor (String) -> Void
    let onBarcode: (String) -> Void
    @State private var isTakingPhoto = false
    @State private var isPicking = false
    @State private var isScanning = false
    @State private var isCameraDenied = false
    @State private var picked: [PhotosPickerItem] = []
    /// Pictures that another app or iCloud did not hand over.
    @State private var missing = 0

    var body: some View {
        Group {
            switch layout {
            case .rows: rows
            case .menu: menu
            }
        }
        .fullScreenCover(isPresented: $isTakingPhoto) {
            CameraView { onPictures([$0]) }.ignoresSafeArea()
        }
        .photosPicker(
            isPresented: $isPicking, selection: $picked, maxSelectionCount: max(room, 1), selectionBehavior: .ordered, matching: .images,
            preferredItemEncoding: .compatible
        )
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await load(items) }
        }
        .sheet(isPresented: $isScanning) { BarcodeSheet { onBarcode($0) }.labelStyles() }
        .alert(tr("picture.missing", missing), isPresented: Binding(get: { missing > 0 }, set: { if !$0 { missing = 0 } })) {
            Button(tr("common.close"), role: .cancel) {}
        } message: {
            Text(tr("picture.missingHint"))
        }
        .alert(tr("camera.denied"), isPresented: $isCameraDenied) {
            Button(tr("common.openSettings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(tr("camera.deniedHint"))
        }
    }

    private var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasCamera {
                Button(tr("picture.take"), systemImage: "camera") { Task { await openCamera() } }
                    .accessibilityIdentifier("picture.take")
                Rule()
            }
            Button(tr("picture.choose"), systemImage: "photo.on.rectangle") { isPicking = true }
                .accessibilityIdentifier("picture.choose")
            Rule()
            Button(tr("picture.barcode"), systemImage: "barcode.viewfinder") { isScanning = true }
                .accessibilityIdentifier("picture.barcode")
            Rule()
            PasteRow {
                PasteButton(supportedContentTypes: [.image, .plainText]) { @Sendable providers in
                    // SwiftUI does not say on which thread it hands over what was pasted. Nobody else keeps the providers.
                    nonisolated(unsafe) let providers = providers
                    Task {
                        let pasted = await Self.read(providers)
                        await take(pasted)
                    }
                }
                .accessibilityIdentifier("picture.paste")
            }
        }
        .rowActionStyle()
        .disabled(room <= 0)
    }

    private var menu: some View {
        Menu {
            if hasCamera { Button(tr("picture.take"), systemImage: "camera") { Task { await openCamera() } } }
            Button(tr("picture.choose"), systemImage: "photo.on.rectangle") { isPicking = true }
            Button(tr("picture.barcode"), systemImage: "barcode.viewfinder") { isScanning = true }
            if UIPasteboard.general.hasImages {
                Button(tr("picture.paste"), systemImage: "doc.on.clipboard") {
                    let images = UIPasteboard.general.images ?? []
                    onPictures(images.compactMap { $0.jpegData(compressionQuality: 0.95) })
                }
            }
        } label: {
            VStack(spacing: 0) {
                Image(systemName: "camera").accessibilityHidden(true)
                Text(tr("today.photo")).font(.footnote.weight(.semibold))
            }
                .padding(.horizontal, Space.s)
                .padding(.vertical, Space.xs)
                .frame(minWidth: 52, minHeight: 52)
                .foregroundStyle(room > 0 ? Theme.accent : Theme.inkSoft)
                .background(Theme.raised, in: .rect(cornerRadius: Radius.panel))
        }
        .disabled(room <= 0)
        .accessibilityLabel(tr("picture.add"))
        .accessibilityIdentifier("picture.add")
    }

    /// Asked for only now, when the person wants to take a photo.
    private func openCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: isTakingPhoto = true
        case .notDetermined: if await AVCaptureDevice.requestAccess(for: .video) { isTakingPhoto = true } else { isCameraDenied = true }
        default: isCameraDenied = true
        }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        var pasted = Pasted()
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) { pasted.pictures.append(data) } else { pasted.missing += 1 }
        }
        take(pasted)
    }

    /// All pictures of one act arrive together and in order, as one message.
    private func take(_ pasted: Pasted) {
        if !pasted.pictures.isEmpty { onPictures(pasted.pictures) }
        if !pasted.texts.isEmpty { onText(pasted.texts.joined(separator: "\n")) }
        missing = pasted.missing
    }

    private nonisolated struct Pasted: Sendable {
        var pictures: [Data] = []
        var texts: [String] = []
        var missing = 0
    }

    private nonisolated static func read(_ providers: [NSItemProvider]) async -> Pasted {
        var pasted = Pasted()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                let data = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(for: .image) { data, _ in continuation.resume(returning: data) }
                }
                if let data { pasted.pictures.append(data) } else { pasted.missing += 1 }
            } else {
                let text = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
                }
                if let text { pasted.texts.append(text) }
            }
        }
        return pasted
    }
}

/// iOS writes the word on its paste button in the language of the phone, so the app's own words stand next to it.
struct PasteRow<Paste: View>: View {
    @ViewBuilder let button: Paste

    var body: some View {
        SplitRow(alignment: .center) {
            Text(tr("picture.pasteCopied"))
        } trailing: {
            button.labelStyle(.iconOnly).buttonBorderShape(.roundedRectangle(radius: Radius.control)).tint(Theme.accent)
        }
        .padding(.vertical, Space.s)
    }
}

/// The system camera. The photo comes straight here and is never saved to the photo library.
private struct CameraView: UIViewControllerRepresentable {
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
        private let parent: CameraView
        init(_ parent: CameraView) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let photo = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) { parent.onPhoto(photo) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// Live scanner where the phone has one, and a field for the digits under the bars everywhere.
private struct BarcodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCode: (String) -> Void
    @State private var digits = ""
    /// The scanner counts as available only once the camera is allowed, so that is asked first.
    @State private var canScan = false
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            LabelList {
                if canScan {
                    Section {
                        BarcodeScanner { finish($0) }
                            .frame(height: 320)
                            .clipShape(.rect(cornerRadius: Radius.panel))
                            .padding(.vertical, Space.m)
                            .accessibilityLabel(tr("picture.barcodeHint"))
                    }
                }
                ListSection(tr("picture.barcodeDigits"), note: tr("picture.barcodeHint")) {
                    TextField(tr("picture.barcodeDigits"), text: $digits, prompt: Text(verbatim: "4820000000000").foregroundStyle(.inkSoft))
                        .keyboardType(.numberPad)
                        .focused($isTyping)
                        .textFieldStyle(FilledFieldStyle())
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("barcode.field")
                }
            }
            .bottomAction {
                Button(tr("picture.barcodeFind")) { finish(digits) }
                    .disabled(!(8...14).contains(digits.filter(\.isNumber).count))
                    .accessibilityIdentifier("barcode.find")
            }
            .navigationTitle(tr("picture.barcode"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } } }
            .task {
                if DataScannerViewController.isSupported, AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                }
                canScan = DataScannerViewController.isSupported && DataScannerViewController.isAvailable
                isTyping = !canScan
            }
        }
    }

    private func finish(_ code: String) {
        dismiss()
        onCode(code.filter(\.isNumber))
    }
}

private struct BarcodeScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean8, .ean13, .itf14])], isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) { controller.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private var onCode: ((String) -> Void)?
        init(_ onCode: @escaping (String) -> Void) { self.onCode = onCode }

        /// The first code counts. The same one is reported many times a second.
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems {
                guard let payload = code.payloadStringValue, let report = onCode else { continue }
                onCode = nil
                report(payload)
            }
        }
    }
}
