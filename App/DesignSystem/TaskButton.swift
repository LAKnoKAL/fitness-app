import SwiftUI

/// Runs one action at a time. A second tap while it runs does nothing, so nothing is stored twice.
struct TaskButton<Content: View>: View {
    let action: () async -> Void
    @ViewBuilder let label: Content
    @State private var isRunning = false

    var body: some View {
        Button {
            guard !isRunning else { return }
            isRunning = true
            Task {
                await action()
                isRunning = false
            }
        } label: { label }
    }
}

extension TaskButton where Content == Text {
    init(_ title: String, action: @escaping () async -> Void) { self.init(action: action) { Text(title) } }
}

extension TaskButton where Content == Label<Text, Image> {
    init(_ title: String, systemImage: String, action: @escaping () async -> Void) {
        self.init(action: action) { Label(title, systemImage: systemImage) }
    }
}
