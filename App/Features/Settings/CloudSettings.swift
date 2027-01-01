import SwiftUI
import TrackerDomain

/// The optional server: what it is for, where it is, what it costs, and one switch for each kind of data.
struct CloudSettings: View {
    @Environment(AppModel.self) private var app
    @State private var address = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var isConnecting = false
    @State private var isDisconnecting = false

    var body: some View {
        LabelList {
            Section { FootNote(tr("cloud.intro")).padding(.vertical, Space.s).listRowSeparator(.hidden) }
            providers
            server
            if app.cloud.capabilities != nil || !agreed.isEmpty { consents }
            if let spent = app.cloud.capabilities?.spentToday, let limit = app.cloud.capabilities?.dailyLimit {
                Section {
                    LabelRow(
                        name: tr("cloud.spent"), value: CloudText.spent(spent, display: app.display),
                        detail: tr("outbound.limit", CloudText.dollars(limit, display: app.display))
                    )
                }
            }
            if app.cloud.address != nil {
                Section {
                    Button(tr("cloud.disconnect"), role: .destructive) { isDisconnecting = true }.rowActionStyle()
                }
            }
        }
        .navigationTitle(tr("cloud.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            app.cloud.checkAgain()
            address = app.cloud.address?.absoluteString ?? ""
        }
        .confirmationDialog(tr("cloud.disconnectQuestion"), isPresented: $isDisconnecting, titleVisibility: .visible) {
            Button(tr("cloud.disconnect"), role: .destructive) {
                do { try app.cloud.disconnect() } catch { problem = UserMessage.text(for: error) }
                address = ""
            }
        }
    }

    /// All ways there are, also the one this app may not use, so that nobody looks for it in vain.
    private var providers: some View {
        ListSection(tr("cloud.providers")) {
            LabelRow(name: tr("cloud.provider.localOnly"), value: tr("cloud.on"), detail: tr("cloud.provider.localOnly.detail"))
            LabelRow(name: tr("cloud.provider.openAIResponses"), value: state, detail: detail)
                .accessibilityIdentifier("cloud.server")
            LabelRow(name: tr("cloud.provider.chatGPTPlan"), value: tr("cloud.unavailable"), detail: tr("cloud.provider.chatGPTPlan.detail"))
        }
    }

    private var state: String {
        switch app.cloud.connection {
        case .none: tr("cloud.off")
        case .checking: tr("cloud.checking")
        case .ready: tr(app.cloud.capabilities?.isSampleData == true ? "cloud.sample" : app.cloud.provider == nil ? "cloud.off" : "cloud.connected")
        case .failed: tr("cloud.noAnswer")
        }
    }

    private var detail: String {
        switch app.cloud.connection {
        case .none, .checking: return tr("cloud.provider.openAIResponses.detail")
        case .failed(let reason): return reason
        case .ready:
            if app.cloud.capabilities?.isSampleData == true { return tr("cloud.sampleData") }
            guard let provider = app.cloud.provider else { return tr("cloud.noAnalysis") }
            return [provider.model, provider.price.map { CloudText.price($0, display: app.display) }].compactMap(\.self).joined(separator: ", ")
        }
    }

    private var server: some View {
        ListSection(tr("cloud.server"), note: (isPaired ? tr("cloud.codeKept") + " " : "") + tr("cloud.serverHint")) {
            FieldRow(tr("cloud.address")) {
                TextField(
                    tr("cloud.address"), text: $address, prompt: Text(verbatim: "https://food.example.com").foregroundStyle(.inkSoft), axis: .vertical
                )
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("cloud.address")
                .filledWords()
                // It has several lines so that a long address is never cut, and Return would add one more.
                .onChange(of: address) { _, new in if new.contains(where: \.isNewline) { address = new.filter { !$0.isNewline } } }
            }
            FieldRow(tr("cloud.code")) {
                SecureField(
                    tr("cloud.code"), text: $code, prompt: Text(isPaired ? tr("cloud.codeSaved") : Display.unknown).foregroundStyle(.inkSoft)
                )
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier("cloud.code")
                .filledWords()
            }
            Button(tr(isConnecting ? "cloud.checking" : isPaired ? "cloud.recheck" : "cloud.connect")) { Task { await connect() } }
                .rowActionStyle()
                .disabled(address.isEmpty || isConnecting || (code.isEmpty && !isPaired))
                .accessibilityIdentifier("cloud.connect")
            if let problem { Notice(.problem, problem) }
        }
    }

    private var isPaired: Bool { app.cloud.address != nil }

    /// What was agreed to earlier. A server that does not answer is no reason to hide the way to take it back.
    private var agreed: [CloudDisclosure] { CloudService.allCases.compactMap { app.cloud.consents.current($0)?.disclosure } }

    private var consents: some View {
        ListSection(tr("cloud.allowed"), note: tr("cloud.allowedHint")) {
            if let disclosure = app.cloud.provider.flatMap(CloudDisclosure.init) ?? agreed.first(where: { $0.service != .foodLookup }) {
                consent(disclosure, title: tr("cloud.consent.analysis"))
            }
            if let disclosure = app.cloud.lookup(in: app).map(CloudDisclosure.init) ?? agreed.first(where: { $0.service == .foodLookup }) {
                consent(disclosure, title: tr("cloud.consent.lookup"))
            }
            if app.cloud.capabilities?.hasProducts == true {
                // The same barcode can stand for another recipe abroad.
                Picker(tr("cloud.market"), selection: Binding(get: { app.preferences.market }, set: { choose(market: $0) })) {
                    ForEach(markets, id: \.self) { Text(Localizer.locale.localizedString(forRegionCode: $0) ?? $0).tag($0) }
                }
            }
        }
    }

    private var markets: [String] {
        let usual = ["UA", "PL", "DE", "CZ", "SK", "RO", "LT", "GB", "US"]
        return usual.contains(app.preferences.market) ? usual : [app.preferences.market] + usual
    }

    private func choose(market: String) {
        Task {
            do { try await app.changePreferences { $0.market = market } } catch { problem = UserMessage.text(for: error) }
        }
    }

    private func consent(_ disclosure: CloudDisclosure, title: String) -> some View {
        Toggle(isOn: Binding(get: { app.cloud.allows(disclosure) }, set: { isAllowed in
            do { try app.cloud.set(disclosure, isAllowed: isAllowed, in: app) } catch { problem = UserMessage.text(for: error) }
        })) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title)
                Text(tr("cloud.consentTo", disclosure.recipient.organization, disclosure.recipient.host) + " " + tr("outbound.retention") + ": "
                    + (disclosure.retentionDays.map { tr("outbound.days", $0) } ?? tr("outbound.retentionUnknown")) + "."
                    + exception(disclosure))
                    .font(.footnote).foregroundStyle(.inkSoft)
            }
            .padding(.vertical, Space.s)
        }
        .tint(Theme.switchOn)
        .accessibilityIdentifier("cloud.consent.\(disclosure.service.rawValue)")
    }

    /// What the line above it would leave out.
    private func exception(_ disclosure: CloudDisclosure) -> String {
        switch disclosure.service {
        case .foodLookup: " " + tr("lookup.withCountry")
        // Sample data stays on the server, and nobody checks it.
        case .openAIResponses where disclosure.retentionDays != 0: " " + tr("outbound.retentionFlagged")
        case .openAIResponses, .chatGPTPlan: ""
        }
    }

    private func connect() async {
        isConnecting = true
        problem = nil
        defer { isConnecting = false }
        do {
            switch try await app.cloud.connect(to: address, code: code) {
            case nil: code = ""
            case .wrongAddress: problem = tr("cloud.addressWrong")
            case .codeMissing: problem = tr("cloud.codeMissing")
            }
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}
