import SwiftUI

/// A sheet that asks before it throws something away. A swipe down closes it only while there is nothing to lose.
private struct CarefulClose: ViewModifier {
    let title: String
    let isUnsaved: Bool
    let id: String
    let close: () -> Void
    @State private var isAsking = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(isUnsaved)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(title) { if isUnsaved { isAsking = true } else { close() } }.accessibilityIdentifier(id)
                }
            }
            .confirmationDialog(tr("common.unsaved"), isPresented: $isAsking, titleVisibility: .visible) {
                Button(tr("common.closeAnyway"), role: .destructive, action: close)
            }
    }
}

/// A screen behind the first one of a sheet. While there is something to lose, the way back asks as well.
private struct CarefulBack: ViewModifier {
    let isUnsaved: Bool
    let id: String
    let close: () -> Void
    @State private var isAsking = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(isUnsaved)
            .navigationBarBackButtonHidden(isUnsaved)
            .toolbar {
                if isUnsaved {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(tr("common.close")) { isAsking = true }.accessibilityIdentifier(id)
                    }
                }
            }
            .confirmationDialog(tr("common.unsaved"), isPresented: $isAsking, titleVisibility: .visible) {
                Button(tr("common.closeAnyway"), role: .destructive, action: close)
            }
    }
}

extension View {
    func carefulBack(isUnsaved: Bool, id: String, close: @escaping () -> Void) -> some View {
        modifier(CarefulBack(isUnsaved: isUnsaved, id: id, close: close))
    }

    /// The button in the corner of a sheet, "Close" or "Cancel".
    func carefulClose(_ title: String, isUnsaved: Bool, id: String, close: @escaping () -> Void) -> some View {
        modifier(CarefulClose(title: title, isUnsaved: isUnsaved, id: id, close: close))
    }
}
