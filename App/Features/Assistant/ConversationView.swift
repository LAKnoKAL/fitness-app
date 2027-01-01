import SwiftUI
import TrackerDomain

/// The thread: what the person said, what the app made of it, and the field for the next sentence.
struct ConversationView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: ConversationModel
    var opensWithPictures = false
    let close: () -> Void
    @FocusState private var fieldIsFocused: Bool

    var body: some View {
        ScrollViewReader { scroll in
            LabelPage {
                if model.turns.isEmpty {
                    if model.isOpening {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if startsWithPicture {
                        if model.attachments.isEmpty { ConversationSources(model: model, layout: .rows) }
                    } else if model.history.isEmpty, model.attachments.isEmpty {
                        ConversationHints { model.text = $0 }
                    }
                }
                ForEach(model.history) { HistoryLine(message: $0) }
                ForEach(model.turns) { turn in
                    TurnView(turn: turn, model: model, close: close).id(turn.id)
                }
            }
            .onChange(of: model.turns.last?.reply == nil) {
                guard let last = model.turns.last else { return }
                withAnimation { scroll.scrollTo(last.id, anchor: .top) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { ConversationComposer(model: model, isFocused: $fieldIsFocused) }
        .navigationTitle(tr("assistant.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadHistory(in: app) }
        .onAppear { if model.turns.isEmpty, !startsWithPicture { fieldIsFocused = true } }
        .onDisappear {
            Task {
                await model.keepDraft(in: app)
                await app.drafts.tidy(in: app)
            }
        }
    }

    /// For a menu, a label, or the camera button on Today, pictures come first and the keyboard waits.
    private var startsWithPicture: Bool { opensWithPictures || model.mode == .menu || model.mode == .label }
}

/// Camera, library, barcode and clipboard, all leading into this conversation.
struct ConversationSources: View {
    @Environment(AppModel.self) private var app
    let model: ConversationModel
    let layout: PictureSources.Layout

    var body: some View {
        PictureSources(layout: layout, room: model.room) { pictures in
            Task { await model.attach(pictures, in: app) }
        } onText: { text in
            model.text = model.text.isEmpty ? text : model.text + "\n" + text
        } onBarcode: { code in
            Task { await model.look(up: code, in: app) }
        }
    }
}

/// Examples in the person's own kind of words. A tap puts one into the field, it is never sent by itself.
private struct ConversationHints: View {
    let choose: (String) -> Void

    var body: some View {
        LabelSection(tr("assistant.examples")) {
            ForEach(["log", "correct", "repeat", "left"], id: \.self) { name in
                if name != "log" { Rule() }
                Button { choose(tr("assistant.example.\(name)")) } label: {
                    LabelRow(name: tr("assistant.example.\(name)"), value: "", detail: tr("assistant.exampleFor.\(name)"))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct HistoryLine: View {
    let message: AssistantMessage

    var body: some View {
        if message.role == .person {
            PersonWords(text: message.text)
        } else {
            Text(message.text).foregroundStyle(.inkSoft).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What the person wrote, on the surface used for everything they fill in.
struct PersonWords: View {
    let text: String

    var body: some View {
        Text(text)
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.raised, in: .rect(cornerRadius: Radius.control))
            .accessibilityLabel(tr("assistant.youWrote", text))
    }
}

/// One exchange. A settled one shrinks to a line.
private struct TurnView: View {
    @Environment(AppModel.self) private var app
    let turn: ConversationModel.Turn
    let model: ConversationModel
    let close: () -> Void
    @State private var isSending = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if !turn.message.text.isEmpty { PersonWords(text: turn.message.text) }
            if !turn.pictures.isEmpty { PictureStrip(pictures: turn.pictures) { Task { await model.reread(turn, in: app) } } }
            if let outcome = turn.outcome {
                OutcomeLine(outcome: outcome) { try await model.undo(turn, in: app) }
            } else if let recipient = turn.analysing {
                HStack(spacing: Space.m) {
                    ProgressView()
                    Text(tr("cloud.working", recipient))
                    Spacer(minLength: Space.s)
                    Button(tr("common.cancel")) { model.cancelAnalysis(of: turn, in: app) }
                        .compactActionStyle()
                        .accessibilityIdentifier("cloud.cancel")
                }
            } else if let reply = turn.reply {
                if let problem = turn.analysisProblem { Notice(.problem, problem + " " + tr("cloud.byHand")) }
                if let other = turn.subject.other { otherVersion(isAnswer: other.notes != nil) }
                ReplyBlock(reply: reply, turn: turn, model: model, close: close)
                if !turn.remarks.isEmpty { FootNote(tr("cloud.remarks", turn.remarks.joined(separator: " "))) }
                if offersHelp(reply) {
                    Button(tr("cloud.ask")) { isSending = true }
                        .secondaryActionStyle()
                        .accessibilityIdentifier("cloud.ask")
                }
            } else {
                ProgressView().accessibilityLabel(tr("assistant.working"))
            }
        }
        .sheet(isPresented: $isSending) {
            OutboundSheet(
                pictures: turn.pictures, mode: turn.message.mode ?? (turn.order == nil ? .log : .menu), note: turn.subject.text,
                onEdited: { Task { await model.reread(turn, in: app) } }
            ) { preview in
                Task { await model.analyse(turn, preview, in: app) }
            }
            .labelStyles()
        }
    }

    /// An answer that came after the person went on, or a new reading of a photo whose entry was checked already. The person's own
    /// version is never lost: the same button leads back to it.
    private func otherVersion(isAnswer: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if !turn.subject.showsAnswer { Notice(.info, tr(isAnswer ? "cloud.held" : "assistant.newReading")) }
            Button(tr(turn.subject.showsAnswer ? "assistant.showMine" : isAnswer ? "cloud.showHeld" : "assistant.showNewReading")) {
                model.swapVersions(of: turn)
            }
            .compactActionStyle()
            .accessibilityIdentifier("assistant.swapVersions")
        }
    }

    /// Only where the phone alone could not help, and only with a server that analyses. It is never started by itself.
    private func offersHelp(_ reply: ConversationModel.Reply) -> Bool {
        guard app.cloud.provider != nil, !turn.pictures.isEmpty else { return false }
        return switch reply {
        case .plate, .nothing, .needsMenu, .failed: true
        case .label(let label): !label.isReadable
        case .order(let order): order.advice?.recommendation == nil
        case .entries(let reviews): turn.notes == nil && reviews.contains { $0.composer.meal.totals[.energy].knownValue == nil }
        default: false
        }
    }
}

/// What was saved, with the way back right next to it.
private struct OutcomeLine: View {
    let outcome: ConversationModel.Outcome
    let undo: () async throws -> Void
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Image(systemName: outcome.isUndone ? "arrow.uturn.backward" : "checkmark")
                    .font(.footnote.weight(.bold)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(outcome.text).fontWeight(.semibold).strikethrough(outcome.isUndone)
                    if outcome.isUndone { Text(tr("operation.undo")).font(.footnote).foregroundStyle(.inkSoft) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("assistant.outcome")
                Spacer(minLength: Space.s)
                if !outcome.isUndone, !outcome.operationIDs.isEmpty {
                    Button(tr("common.undo")) { Task { await takeBack() } }
                        .compactActionStyle()
                        .accessibilityIdentifier("assistant.undo")
                }
            }
            if let failure { Notice(.problem, failure) }
        }
    }

    private func takeBack() async {
        do {
            try await undo()
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Text field with the four kinds of request above it.
private struct ConversationComposer: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    @Bindable var model: ConversationModel
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(spacing: Space.s) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: Space.s) {
                        ForEach(modes, id: \.self) { mode in
                            Button(tr("assistant.mode.\(mode.rawValue)")) { model.mode = model.mode == mode ? nil : mode }
                                .buttonStyle(ChoiceButtonStyle(isChosen: mode == shownMode))
                                .accessibilityAddTraits(mode == shownMode ? .isSelected : [])
                                .accessibilityIdentifier("assistant.mode.\(mode.rawValue)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
                // Runs to both edges of the screen, where a cut chip says that more follow.
                .contentMargins(.horizontal, Space.l, for: .scrollContent)
                .padding(.horizontal, -Space.l)
                .animation(.smooth, value: shownMode)
                .onChange(of: shownMode) { withAnimation { scroll.scrollTo(modes[0], anchor: .leading) } }
            }
            if !model.attachments.isEmpty {
                PictureStrip(pictures: model.attachments, onRemove: { picture in Task { await model.detach(picture, in: app) } }) {
                    Task { await model.picturesChanged(in: app) }
                }
            }
            if model.preparing > 0 {
                HStack(spacing: Space.s) {
                    ProgressView()
                    Text(tr("picture.preparing", model.preparing)).font(.footnote).foregroundStyle(.inkSoft)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if let problem = model.problem { Notice(.problem, problem) }
            if size.isAccessibilitySize {
                // Next to two buttons the field would hold three letters.
                field
                HStack(spacing: Space.s) {
                    ConversationSources(model: model, layout: .menu)
                    Spacer(minLength: 0)
                    send
                }
            } else {
                HStack(alignment: .bottom, spacing: Space.s) {
                    ConversationSources(model: model, layout: .menu)
                    field
                    send
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background { Theme.paper.overlay(alignment: .top) { Rule() }.ignoresSafeArea(edges: .bottom) }
        .task(id: model.text) { await model.suggestMode(in: app) }
    }

    private var field: some View {
        TextField(tr("assistant.field"), text: $model.text, prompt: Text(prompt).foregroundStyle(.inkSoft), axis: .vertical)
            .lineLimit(1...5)
            .padding(Space.m)
            .frame(minHeight: 52)
            .background(Theme.raised, in: .rect(cornerRadius: Radius.panel))
            .focused(isFocused)
            .accessibilityIdentifier("assistant.field")
    }

    private var send: some View {
        Button(tr("assistant.send")) {
            // The answer needs the room the keyboard takes.
            isFocused.wrappedValue = false
            Task { await model.send(in: app) }
        }
        .buttonStyle(PrimaryButtonStyle(isWide: false))
        .disabled(!model.canSend)
        .accessibilityIdentifier("assistant.send")
    }

    private var shownMode: AssistantMode? { model.mode ?? model.suggestedMode }

    /// The chosen or suggested one stands first. Further back it would be cut by an edge, or cut another one.
    private var modes: [AssistantMode] {
        let all: [AssistantMode] = [.log, .menu, .label, .correction]
        return all.filter { $0 == shownMode } + all.filter { $0 != shownMode }
    }
    private var prompt: String { tr("assistant.prompt.\(shownMode?.rawValue ?? "log")") }
}
