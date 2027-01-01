import CryptoKit
import SwiftUI
import TrackerDomain
import TrackerInbox

/// Everything that would leave the phone, to whom, why and for how long. Nothing goes before the button.
struct OutboundSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let pictures: [Picture]
    let mode: AssistantMode
    @State var note: String
    /// The pixels of a picture were changed here. The draft has to know, or the covered part would come back.
    let onEdited: () -> Void
    let onSend: (OutboundPreview) -> Void
    /// What the person chose. Without a choice the app takes the text when there is enough of it.
    @State private var parts: [String: Part] = [:]
    @State private var usual: [String: Part] = [:]
    /// Lines that are not sent, by picture. Addresses and the like are in here from the start.
    @State private var leftOut: [String: LeftOut] = [:]
    @State private var preview: OutboundPreview?
    @State private var problem: String?
    @State private var opened: Picture?

    /// Text read on the phone is usually enough for a label or a menu. A plate has none.
    enum Part: String, CaseIterable { case text, picture, nothing }

    struct LeftOut: Hashable {
        /// The reading these lines belong to.
        let edition: Int
        var lines: Set<Int>
        /// Found by the app, not chosen by the person.
        let personal: Set<Int>
    }

    var body: some View {
        NavigationStack {
            LabelList {
                if let provider = app.cloud.provider {
                    if case .failed(let reason) = app.cloud.connection {
                        Notice(.problem, reason, actionTitle: tr("common.retry")) { Task { await app.cloud.refresh() } }
                            .accessibilityIdentifier("outbound.noServer")
                    }
                    recipient(provider)
                    ForEach(Array(pictures.enumerated()), id: \.element.id) { index, picture in
                        pictureSection(picture, title: pictures.count == 1 ? tr("picture.title") : tr("picture.number", index + 1, pictures.count))
                    }
                    ListSection(tr("outbound.note")) {
                        TextField(tr("outbound.note"), text: $note, prompt: Text(tr("outbound.note")).foregroundStyle(.inkSoft), axis: .vertical)
                            .textFieldStyle(FilledFieldStyle())
                            .listRowSeparator(.hidden)
                            .accessibilityIdentifier("outbound.note")
                        if !personalInNote.isEmpty {
                            Notice(.caution, tr("outbound.notePersonal"), actionTitle: tr("outbound.noteClean"), action: cleanNote)
                                .accessibilityIdentifier("outbound.notePersonal")
                        }
                    }
                    details(provider)
                    Section {
                        FootNote(tr("outbound.never")).padding(.vertical, Space.s)
                        if let problem { Notice(.problem, problem) }
                    }
                } else {
                    EmptyNote(tr("cloud.notReady"), hint: tr("cloud.notReadyHint")) {
                        Button(tr("common.retry")) { Task { await app.cloud.refresh() } }.secondaryActionStyle()
                    }
                }
            }
            .bottomAction {
                Button(tr(isAllowed ? "outbound.send" : "outbound.allowAndSend")) { send() }
                    // Who gets it and for how long is what the server says now, not what it said this morning.
                    .disabled(preview == nil || app.cloud.connection != .ready)
                    .accessibilityIdentifier("outbound.send")
            }
            .navigationTitle(tr("outbound.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } } }
            .task { await app.cloud.refresh() }
            .task(id: Subject(
                parts: parts, note: note, leftOut: leftOut, editions: pictures.map(\.edition), provider: app.cloud.provider
            )) { await prepare() }
            .fullScreenCover(item: $opened) { PictureEditor(picture: $0, onRemove: nil, onChanged: onEdited) }
        }
    }

    /// The words are the person's own, so nothing is taken out of them without a tap.
    private var noteLines: [String] { note.components(separatedBy: .newlines) }
    private var personalInNote: Set<Int> { PersonalLines.find(in: noteLines) }

    private func cleanNote() {
        let personal = personalInNote
        note = noteLines.enumerated().filter { !personal.contains($0.offset) }.map(\.element).joined(separator: "\n")
    }

    private struct Subject: Hashable {
        let parts: [String: Part]
        let note: String
        let leftOut: [String: LeftOut]
        let editions: [Int]
        let provider: ProviderDescriptor?
    }

    private var isAllowed: Bool { app.cloud.provider.flatMap(CloudDisclosure.init).map(app.cloud.allows) ?? false }

    /// Who gets it and for how long. The button is also the permission, so this stands before everything else.
    private func recipient(_ provider: ProviderDescriptor) -> some View {
        let isSample = app.cloud.capabilities?.isSampleData == true
        return Section {
            LabelRow(name: tr("outbound.recipient"), value: provider.recipient?.organization ?? "", detail: isSample ? tr("cloud.sampleData") : nil,
                     valueDetail: provider.recipient.map { tr("outbound.via", $0.host) })
                .accessibilityIdentifier("outbound.recipient")
            LabelRow(name: tr("outbound.retention"),
                     value: provider.retentionDays.map { tr("outbound.days", $0) } ?? tr("outbound.retentionUnknown").capitalizedFirst,
                     detail: isSample ? nil : tr("outbound.retentionNote") + " " + tr("outbound.retentionFlagged"))
        }
    }

    private func details(_ provider: ProviderDescriptor) -> some View {
        ListSection(tr("outbound.details")) {
            LabelRow(name: tr("outbound.purpose"), value: tr("outbound.purpose.\(mode.rawValue)"))
            LabelRow(name: tr("outbound.language"), value: tr("outbound.language.\(app.preferences.language.rawValue)"))
            LabelRow(name: tr("outbound.model"), value: provider.model ?? "", detail: provider.price.map { CloudText.price($0, display: app.display) })
            if let spent = app.cloud.capabilities?.spentToday, let limit = app.cloud.capabilities?.dailyLimit {
                LabelRow(
                    name: tr("cloud.spent"), value: CloudText.spent(spent, display: app.display),
                    detail: tr("outbound.limit", CloudText.dollars(limit, display: app.display))
                )
            }
            if let preview {
                if let most = provider.price?.most(for: preview.request) {
                    LabelRow(name: tr("outbound.cost"), value: tr("outbound.costUpTo", CloudText.atMost(most, display: app.display)))
                        .accessibilityIdentifier("outbound.cost")
                }
                LabelRow(name: tr("outbound.size"), value: Int64(preview.byteCount).formatted(.byteCount(style: .file).locale(Localizer.locale)))
            }
        }
    }

    private func pictureSection(_ picture: Picture, title: String) -> some View {
        let possible = Part.allCases.filter { $0 == .nothing || ($0 == .text ? hasText(picture) : takesPictures) }
        return ListSection(title) {
            PictureStrip(pictures: [picture], onChanged: onEdited).padding(.vertical, Space.s).listRowSeparator(.hidden)
            ChoiceRow(
                options: possible.map(Optional.some), selection: Binding(get: { chosen(picture) }, set: { parts[picture.id] = $0 }),
                title: { $0.map { tr("outbound.part.\($0.rawValue)") } ?? "" }, id: { "outbound.\(picture.id)." + ($0?.rawValue ?? "") }
            )
            .listRowSeparator(.hidden)
            switch chosen(picture) {
            case .text:
                // The very text that is sent, taken from the request itself.
                Text(sentText(picture) ?? "").font(.footnote).foregroundStyle(.inkSoft).padding(.vertical, Space.s)
                    .accessibilityIdentifier("outbound.text")
                if let reading = picture.reading { LineChoice(lines: reading.lines.map(\.text), leftOut: lines(of: picture)) }
            case .picture:
                // The very pixels that are sent, taken from the request itself.
                if let sent = sentPicture(picture) {
                    Button { opened = picture } label: {
                        Image(uiImage: sent).resizable().scaledToFit().frame(maxHeight: 320).clipShape(.rect(cornerRadius: Radius.control))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, Space.s)
                    .accessibilityLabel(tr("outbound.sentPicture", lines(of: picture).wrappedValue.count))
                    .accessibilityHint(tr("picture.openHint"))
                    .accessibilityIdentifier("outbound.picture")
                    .listRowSeparator(.hidden)
                }
                FootNote(tr("outbound.metadata")).padding(.vertical, Space.s)
                if let reading = picture.reading, !reading.lines.isEmpty {
                    LineChoice(lines: reading.lines.map(\.text), leftOut: lines(of: picture), isPicture: true)
                }
            case .nothing: FootNote(tr("outbound.skipped")).padding(.vertical, Space.s)
            case nil: ProgressView().accessibilityLabel(tr("assistant.working"))
            }
        }
    }

    private func hasText(_ picture: Picture) -> Bool { !(picture.reading?.lines.isEmpty ?? true) }
    private var takesPictures: Bool { app.cloud.provider?.capabilities.contains(.pictures) ?? false }

    /// Read from the request, so the screen cannot name one thing while another is sent.
    private func chosen(_ picture: Picture) -> Part? {
        guard let preview else { return parts[picture.id] ?? usual[picture.id] }
        return switch preview.request.inputs.first(where: { $0.id == picture.id })?.content {
        case .text: .text
        case .picture: .picture
        case nil: .nothing
        }
    }

    private func sentPicture(_ picture: Picture) -> UIImage? {
        guard case .picture(let jpeg) = preview?.request.inputs.first(where: { $0.id == picture.id })?.content else { return nil }
        return UIImage(data: jpeg.data)
    }

    private func sentText(_ picture: Picture) -> String? {
        guard case .text(let text) = preview?.request.inputs.first(where: { $0.id == picture.id })?.content else { return nil }
        return text
    }

    private func lines(of picture: Picture) -> Binding<Set<Int>> {
        Binding(get: { leftOut[picture.id]?.lines ?? [] }, set: { leftOut[picture.id]?.lines = $0 })
    }

    /// Builds the request again after each change. What is shown is what goes.
    private func prepare() async {
        preview = nil
        problem = nil
        guard let provider = app.cloud.provider, let limits = app.cloud.capabilities?.limits else { return }
        var inputs: [FoodAnalysisRequest.Input] = [], pictureCount = 0
        for picture in pictures {
            let reading = await picture.finishedReading()
            guard !Task.isCancelled else { return }
            if leftOut[picture.id]?.edition != picture.edition {
                let personal = PersonalLines.find(in: reading?.lines.map(\.text) ?? [])
                leftOut[picture.id] = LeftOut(edition: picture.edition, lines: personal, personal: personal)
            }
            let lineCount = reading?.lines.count ?? 0
            let part = parts[picture.id] ?? (lineCount >= 4 ? .text : takesPictures ? .picture : lineCount > 0 ? .text : .nothing)
            usual[picture.id] = part
            switch part {
            case .nothing: continue
            case .text:
                if let input = reading.flatMap({ FoodAnalysisRequest.Input($0, without: leftOut[picture.id]?.lines ?? []) }) { inputs.append(input) }
            case .picture:
                pictureCount += 1
                guard let jpeg = await picture.small(
                    maxBytes: min(FoodAnalysisRequest.Limits.pictureBytes / 2, limits.pictureBytes), covering: leftOut[picture.id]?.lines ?? []
                ) else {
                    problem = tr("picture.unreadable")
                    return
                }
                inputs.append(.init(id: picture.id, content: .picture(jpeg)))
            }
        }
        guard !Task.isCancelled else { return }
        guard pictureCount <= limits.pictures else {
            problem = tr("outbound.tooManyPictures", limits.pictures)
            return
        }
        do {
            let language = app.preferences.language
            preview = OutboundPreview(request: try FoodAnalysisRequest(
                id: RequestIdentity.id(mode, language, note, inputs), mode: mode, language: language, note: note, inputs: inputs
            ), provider: provider)
        } catch FoodAnalysisRequest.Problem.nothingToSend where !takesPictures {
            problem = tr("cloud.failure.unsupportedInput")
        } catch let error as FoodAnalysisRequest.Problem {
            problem = CloudText.problem(error)
        } catch {
            problem = UserMessage.text(for: error)
        }
    }

    private func send() {
        guard let preview, let disclosure = CloudDisclosure(preview.provider) else { return }
        do {
            // The button names the permission, so pressing it is the yes for this recipient and these terms.
            if !isAllowed { try app.cloud.set(disclosure, isAllowed: true, in: app) }
            dismiss()
            onSend(preview)
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}

/// The same content gets the same identifier while the app runs. After a lost connection, sending it again within ten
/// minutes then fetches the finished answer from the server instead of paying for a second one.
private enum RequestIdentity {
    /// Random, so the identifier says nothing about the content.
    private static let salt = UUID().uuidString

    static func id(_ mode: AssistantMode, _ language: AppLanguage, _ note: String, _ inputs: [FoodAnalysisRequest.Input]) -> UUID {
        var hash = SHA256()
        func add(_ data: Data) {
            withUnsafeBytes(of: data.count) { hash.update(bufferPointer: $0) }
            hash.update(data: data)
        }
        for part in [salt, mode.rawValue, language.rawValue, note] { add(Data(part.utf8)) }
        for input in inputs {
            add(Data(input.id.utf8))
            switch input.content {
            case .text(let text): add(Data(text.utf8))
            case .picture(let picture): add(picture.data)
            }
        }
        var bytes = Array(hash.finalize().prefix(16))
        // Version 8, "made by a rule of its own", and the variant of RFC 9562.
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
    }
}

/// Every line that was read, with a mark on the ones that are sent. Closed until somebody wants to choose.
private struct LineChoice: View {
    let lines: [String]
    @Binding var leftOut: Set<Int>
    /// The picture goes, so a line that is left out is painted over in it.
    var isPicture = false

    var body: some View {
        DisclosureGroup {
            ForEach(lines.indices, id: \.self) { index in
                let isSent = !leftOut.contains(index)
                Button { leftOut.formSymmetricDifference([index]) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Image(systemName: isSent ? "checkmark.square.fill" : "square").accessibilityHidden(true)
                        Text(lines[index]).strikethrough(!isSent).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(isSent ? Theme.ink : Theme.inkSoft)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSent ? .isSelected : [])
            }
        } label: {
            Text(leftOut.isEmpty ? tr("outbound.lines") : tr(isPicture ? "outbound.linesCovered" : "outbound.linesLeftOut", leftOut.count))
                .font(.subheadline.weight(.semibold))
                .padding(.vertical, Space.s)
                .accessibilityIdentifier("outbound.lines")
        }
        .labelDisclosure()
    }
}

/// Plain words for prices, limits and what went wrong.
enum CloudText {
    /// With cents, and with a tenth of a cent where a small price needs it.
    static func dollars(_ value: Rational, display: Display) -> String {
        let value = value.rounded(places: value < 1 ? 3 : 2)
        let places = value.isZero ? 0 : value.rounded(places: 2) == value ? 2 : 3
        return tr("outbound.dollars", display.number(value, places: places))
    }

    /// The most something can cost. Rounded up, so it never looks cheaper than it is.
    static func atMost(_ value: Rational, display: Display) -> String {
        let places = value < 1 ? 3 : 2, near = value.rounded(places: places)
        return dollars(near < value ? near + Rational(1, places == 3 ? 1000 : 100) : near, display: display)
    }

    /// What was spent. A little is not nothing.
    static func spent(_ value: Rational, display: Display) -> String {
        let least = Rational(1, 1000)
        return value.isPositive && value < least ? "< " + dollars(least, display: display) : dollars(value, display: display)
    }

    static func price(_ price: ProviderDescriptor.TokenPrice, display: Display) -> String {
        tr("cloud.price", dollars(price.input, display: display), dollars(price.output, display: display))
    }

    static func failure(_ failure: AnalysisFailure) -> String {
        let text = tr("cloud.failure.\(failure.code.rawValue)")
        guard let seconds = failure.retryAfterSeconds, seconds > 0 else { return text }
        return text + " " + tr("cloud.retryAfter", max(1, (seconds + 59) / 60))
    }

    static func failure(_ failure: FoodLookupError) -> String {
        // The other sentence speaks of the analysis. The client answers the same when the pairing code has changed.
        if failure == .notConfigured { return tr("lookup.notConfigured") }
        let code: AnalysisFailure.Code
        var seconds: Int?
        switch failure {
        case .consentRequired: code = .consentRequired
        case .notConfigured: code = .notConfigured
        case .offline: code = .offline
        case .timeout: code = .timeout
        case .rateLimited(let wait): (code, seconds) = (.rateLimited, wait)
        case .malformed: code = .malformed
        case .cancelled: code = .cancelled
        case .providerFailure: code = .providerFailure
        }
        return Self.failure(AnalysisFailure(code, retryAfterSeconds: seconds))
    }

    static func problem(_ problem: FoodAnalysisRequest.Problem) -> String {
        switch problem {
        case .nothingToSend, .emptyText: tr("outbound.nothing")
        case .noteTooLong: tr("outbound.noteTooLong")
        default: tr("outbound.tooLarge")
        }
    }
}
