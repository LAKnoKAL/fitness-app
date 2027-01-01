import SwiftUI
import TrackerDomain

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch app.phase {
            case .opening:
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
            case .failed(let message):
                if app.isDamaged {
                    DamagedDiaryView()
                } else {
                    LabelPage {
                        EmptyNote(tr("common.openFailed"), hint: message) {
                            Button(tr("common.retry")) { Task { await app.open() } }.primaryActionStyle()
                        }
                    }
                }
            case .ready:
                if app.preferences.hasFinishedOnboarding {
                    MainTabs()
                } else {
                    OnboardingView()
                }
            }
        }
        .labelStyles()
        .keepsFieldsInView()
        .onAppear { app.appearance.apply() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await app.becameActive() } }
        }
        .environment(\.locale, Localizer.locale)
        // A new language rebuilds every screen, including cached titles.
        .id(app.preferences.language)
    }
}

struct MainTabs: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var router = app.router
        TabView(selection: $router.tab) {
            ForEach(AppTab.allCases) { tab in
                TabRoot(tab: tab)
                    .tabItem { Label(tr("tab.\(tab.rawValue)"), systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .sheet(item: $router.sheet) { sheet in SheetContent(sheet: sheet).labelStyles() }
    }
}

private extension AppTab {
    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .diary: "book"
        case .pills: "pills"
        case .reports: "chart.bar"
        }
    }
}

/// One tab: its navigation stack plus the bar that stays in reach everywhere.
private struct TabRoot: View {
    @Environment(AppModel.self) private var app
    let tab: AppTab

    var body: some View {
        @Bindable var router = app.router
        NavigationStack(path: $router[path: tab]) {
            root
                .safeAreaInset(edge: .bottom, spacing: 0) { ActionBar() }
                .navigationDestination(for: Route.self) { route in
                    RouteContent(route: route).safeAreaInset(edge: .bottom, spacing: 0) { ActionBar() }
                }
        }
    }

    @ViewBuilder private var root: some View {
        switch tab {
        case .today: TodayView()
        case .diary: DiaryView()
        case .pills: PillsView()
        case .reports: ReportsView()
        }
    }
}

/// Undo for the last change and the way to add something: a sentence, a photo, or everything else behind "Add".
private struct ActionBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    @State private var text = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: Space.s) {
            if let offer = app.undoOffer {
                UndoBanner(offer: offer).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(alignment: .bottom, spacing: Space.s) {
                QuickField(text: $text, isFocused: $isTyping)
                if text.isEmpty {
                    Button { app.router.present(.add(.menu)) } label: {
                        // At the largest sizes the word would leave no room for the field next to it. Set as text, the
                        // symbol grows with the field.
                        if size.isAccessibilitySize {
                            Text(Image(systemName: "plus")).padding(.vertical, Space.xs)
                        } else {
                            Text(tr("common.add"))
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(isWide: false))
                    .accessibilityLabel(tr("common.add"))
                    .accessibilityIdentifier("add.button")
                } else {
                    Button(tr("today.review"), action: send)
                        .buttonStyle(PrimaryButtonStyle(isWide: false))
                        .accessibilityIdentifier("quick.send")
                }
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background { Theme.paper.overlay(alignment: .top) { Rule() }.ignoresSafeArea(edges: .bottom) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(.snappy, value: app.undoOffer)
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        text = ""
        // A field that keeps its focus brings the keyboard back when the conversation closes.
        isTyping = false
        app.router.present(.add(.message(message)))
    }
}

/// One sentence or a photo. The answer is always a proposal to review.
private struct QuickField: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding

    private var prompt: Text { Text(tr(size.isAccessibilitySize ? "today.quickFieldShort" : "today.quickField")).foregroundStyle(.inkSoft) }

    var body: some View {
        HStack(alignment: .bottom, spacing: Space.xs) {
            TextField(tr("today.quickField"), text: $text, prompt: prompt, axis: .vertical)
                .lineLimit(1...4)
                .focused(isFocused)
                .padding(.vertical, Space.m)
                .accessibilityIdentifier("quick.field")
            if text.isEmpty {
                Button { app.router.present(.add(.camera)) } label: {
                    VStack(spacing: 0) {
                        Image(systemName: "camera").accessibilityHidden(true)
                        if !size.isAccessibilitySize { Text(tr("today.photo")).font(.footnote.weight(.semibold)) }
                    }
                    .frame(minWidth: 48, minHeight: 52)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("today.photo"))
                .foregroundStyle(Theme.accent)
                .accessibilityIdentifier("today.photo")
            }
        }
        .padding(.leading, Space.m)
        .padding(.trailing, Space.xs)
        .frame(minHeight: 52)
        .background(Theme.raised, in: .rect(cornerRadius: Radius.panel))
    }
}

/// Every pushed screen.
struct RouteContent: View {
    let route: Route

    var body: some View {
        switch route {
        case .meal(let id): MealDetailView(mealID: id)
        case .mealHistory(let id): MealHistoryView(mealID: id)
        case .contributors(let nutrient, let range): ContributorsView(nutrient: nutrient, range: range)
        case .activity(let day): ActivityView(day: day)
        case .batch(let id): BatchView(batchID: id)
        case .foodLibrary: FoodLibraryView()
        case .food(let id): FoodDetailView(foodID: id)
        case .recipe(let id): RecipeView(recipeID: id)
        case .weight: WeightView()
        case .product(let id): ProductView(productID: id)
        case .doseHistory(let id, let day): DoseHistoryView(productID: id, startsAt: day)
        case .nutrientCoverage(let range): NutrientCoverageView(range: range)
        case .metric(let metric, let page): MetricView(metric: metric, page: page)
        case .goals: GoalsView()
        }
    }
}

/// Every sheet, each with its own navigation stack.
struct SheetContent: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .add(let start): AddSheet(start: start)
        case .settings: SettingsView()
        case .editMeal(let id): MealEditorSheet(mealID: id)
        case .weightEntry: WeightEntrySheet()
        case .productEditor(let id): ProductEditorSheet(productID: id)
        case .dose(let id): DoseSheet(occurrenceID: id)
        }
    }
}
