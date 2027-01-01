#if DEBUG
import notify
import SwiftUI
import TrackerDomain

/// Opens one screen directly, so every screen can be looked at in both themes and at every text size.
enum DebugScreens {
    /// Drafts wait for the person. A screen that ends in "Answer", such as "photoLabelAnswer", sends its own.
    private(set) static var sendsDraft = false
    /// Then the page of the dish that was recommended.
    private(set) static var opensDish = false

    private static func say(_ text: String, _ app: AppModel) { app.router.present(.add(.message(text))) }

    /// Leaves pictures and words the way another app would share them, then opens the draft.
    private static func show(_ pictures: [Data], _ note: String?, _ app: AppModel, as mode: AssistantMode = .label) async {
        let id = UUID()
        await app.drafts.keep(
            id, mode: mode, note: note, pictures: pictures.enumerated().map { ("img-\($0.offset + 1)", $0.element) }, in: app
        )
        app.router.present(.add(.draft(id)))
    }

    private static func present(_ view: some View, _ app: AppModel, hasBar: Bool = false) {
        let content = Group { if hasBar { view } else { NavigationStack { view } } }
        let host = UIHostingController(rootView: content.labelStyles().environment(app).environment(\.locale, Localizer.locale))
        host.modalPresentationStyle = .fullScreen
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.rootViewController?
            .present(host, animated: false)
    }

    static func open(_ screen: String, in app: AppModel) async {
        sendsDraft = screen.hasSuffix("Answer")
        opensDish = screen == "photoDishAnswer"
        let name = sendsDraft ? String(screen.dropLast("Answer".count)) : screen
        let router = app.router
        let meals = (try? await app.load { try $0.fetch(MealEntry.self).map(\.value) }) ?? []
        let today = meals.filter { app.calendar.localDate(of: $0.instant) == app.today && $0.state == .consumed }
        let batch = (try? await app.load { try $0.fetch(Batch.self).first?.id }) ?? nil
        let food = (try? await app.load { try $0.fetch(FoodItem.self).first?.id }) ?? nil
        let recipe = (try? await app.load { try $0.fetch(Recipe.self).first?.id }) ?? nil
        let big = (try? await app.load { try $0.fetch(MealEntry.self) })?
            .filter { $0.value.state == .consumed }.max { $0.value.components.count < $1.value.components.count }
        switch name {
        case "diary": router.tab = .diary
        case "pills": router.tab = .pills
        case "reports": router.tab = .reports
        case "meal": if let meal = today.first { router.push(.meal(meal.id)) }
        case "bigmeal": if let meal = today.max(by: { $0.components.count < $1.components.count }) { router.push(.meal(meal.id)) }
        case "history": if let meal = today.first { router.push(.mealHistory(meal.id)) }
        case "contributors": router.push(.contributors(.energy, DayRange(day: app.today)))
        case "library": router.show(.diary, .foodLibrary)
        case "food": if let food { router.show(.diary, .food(food)) }
        case "weight": router.show(.diary, .weight)
        case "goals": router.show(.diary, .goals)
        case "batch": if let batch { router.show(.diary, .batch(batch)) }
        case "recipe": if let recipe { router.show(.diary, .recipe(recipe)) }
        case "quantity": if let part = big?.value.components.first { present(QuantitySheet(component: part) { _ in }, app, hasBar: true) }
        case "picker": present(FoodPickerSheet { _ in }, app, hasBar: true)
        case "caloriesOnly": present(CaloriesOnlyForm { _ in }, app)
        case "foodNew": present(FoodEditorForm(draft: FoodDraftForm(), itemID: nil) { _ in }, app)
        case "move": if let big { present(MoveMealSheet(meal: big), app, hasBar: true) }
        case "split": if let big { present(SplitMealSheet(meal: big), app, hasBar: true) }
        case "saveRecipe": if let big { present(SaveRecipeSheet(meal: big.value), app, hasBar: true) }
        case "crop":
            if let picture = Picture(id: "img-1", data: DebugPictures.plate) {
                present(PictureEditor(picture: picture, onRemove: {}, onChanged: {}), app, hasBar: true)
            }
        case "add": router.present(.add(.menu))
        case "chat": router.present(.add(.camera))
        case "chatLog": say("200 г курки, гречка 150 г і сирники 2 шт", app)
        case "chatChange": say("сиру було не 50, а 30 г", app)
        case "chatQuestion": say("коктейль 500 мл на двох", app)
        case "chatDay": say("скільки калорій лишилось?", app)
        case "chatPlan": say("з’їв лосось з картоплею", app)
        case "chatPills": say("випив вітамін D", app)
        case "chatUnknown": say("виправ борщ на 300 г", app)
        case "photoEmpty": router.present(.add(.camera))
        case "photoLabel": await show(DebugPictures.label, "200 г", app)
        case "photoLabelOpen": await show(DebugPictures.label, nil, app)
        case "photoHard": await show([DebugPictures.hardLabel], nil, app)
        case "photoMenu": await show(DebugPictures.menu, "Підбери обід", app, as: .menu)
        case "photoDish": await show([DebugPictures.dish], "Підбери обід", app, as: .menu)
        case "photoSupplement": await show([DebugPictures.supplement], nil, app)
        case "photoPlate": await show([DebugPictures.plate], nil, app, as: .log)
        case "photoNoTable": await show([DebugPictures.plate], nil, app)
        case "photoDraft": await app.drafts.keep(UUID(), mode: .log, note: nil, pictures: [("img-1", DebugPictures.plate)], in: app)
        case "past": router.present(.add(.pastMessages))
        case "copy": if let meal = today.first { router.present(.add(.copyMeal(meal.id))) }
        case "edit": if let meal = today.first { router.present(.editMeal(meal.id)) }
        case "settings": router.present(.settings)
        case "habits": present(HabitsView(), app)
        case "cloudOff": present(CloudSettings(), app)
        case "cloud":
            app.cloud.pretendConnected()
            present(CloudSettings(), app)
        case "photoOutbound":
            app.cloud.pretendConnected()
            let pictures = [DebugPictures.order, DebugPictures.plate].enumerated().compactMap { Picture(id: "img-\($0.offset + 1)", data: $0.element) }
            present(OutboundSheet(pictures: pictures, mode: .log, note: "вечеря вдома", onEdited: {}) { _ in }, app, hasBar: true)
        case "onboarding": present(OnboardingView(), app, hasBar: true)
        case "startingValues": present(StartingValuesView(), app)
        case "ideas": say("підбери вечерю", app)
        case "undoBar": _ = try? await app.perform { try $0.setState(mealID: today[0].id, to: .voided) }
        case "weightEntry": router.present(.weightEntry)
        case "product": router.present(.productEditor(nil))
        default:
            for open in [ActivityDemo.open, PillsDemo.open, ReportsDemo.open] where await open(name, app) { break }
        }
        // Text recognition takes its time in the simulator.
        try? await Task.sleep(for: .milliseconds(name.hasPrefix("photo") ? 9000 : 900))
        notify_register_dispatch("tracker.screen.next", &pageTurns, .main) { _ in
            MainActor.assumeIsolated { _ = scroll(turnsPage: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { announce() } }
        }
        notify_register_check("tracker.screen.more", &more)
        announce()
    }

    // MARK: Screenshots

    // The script that photographs the screens waits for "ready", and asks for the "next" page as long as there is "more".
    private static var pageTurns = NOTIFY_TOKEN_INVALID, more = NOTIFY_TOKEN_INVALID

    private static func announce() {
        notify_set_state(more, scroll(turnsPage: false) ? 1 : 0)
        notify_post("tracker.screen.ready")
    }

    /// Whether the front screen goes on below, and moves it on by almost one height when asked.
    private static func scroll(turnsPage: Bool) -> Bool {
        var front = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.rootViewController
        while let next = front?.presentedViewController { front = next }
        var views = [front?.view].compactMap(\.self), pages: [UIScrollView] = []
        while let view = views.popLast() {
            views += view.subviews
            if let page = view as? UIScrollView, !(page is UITextView), page.window != nil, page.bounds.height > 200 { pages.append(page) }
        }
        guard let page = pages.max(by: { $0.contentSize.height < $1.contentSize.height }) else { return false }
        let inset = page.adjustedContentInset, last = page.contentSize.height + inset.bottom - page.bounds.height
        guard last > page.contentOffset.y + 24 else { return false }
        if turnsPage {
            let step = page.bounds.height - inset.top - inset.bottom - 60
            page.setContentOffset(CGPoint(x: page.contentOffset.x, y: min(last, page.contentOffset.y + max(200, step))), animated: false)
        }
        return true
    }
}
#endif
