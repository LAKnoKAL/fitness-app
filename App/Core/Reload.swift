import SwiftUI

/// Re-runs a load when the thing shown changes or when anything in the diary is saved.
struct ReloadKey<Subject: Hashable>: Hashable {
    let subject: Subject
    let version: Int
}

extension View {
    func reloads<Subject: Hashable>(
        for subject: Subject, in app: AppModel, _ action: @escaping () async -> Void
    ) -> some View {
        task(id: ReloadKey(subject: subject, version: app.changeCount)) { await action() }
    }
}
