import AVFoundation
import SwiftUI

/// What the app may ask the iPhone for besides alerts, which stand further down with the reminders. Each is asked for
/// where it is needed. Here a person sees the answer and can change it.
struct PermissionRows: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShowingHealth = false
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        Section {
            if app.health.isAvailable {
                Button { isShowingHealth = true } label: {
                    LabelRow(
                        name: tr("health.title"), value: tr(app.health.readsActivity ? "health.connected" : "health.notConnected"),
                        opens: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("permissions.health")
            }
            if canChangeCamera {
                Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: { cameraRow }
                    .buttonStyle(.plain)
            } else {
                cameraRow
            }
        } header: {
            ListTitle(tr("settings.permissions"))
        } footer: {
            FootNote(tr("settings.permissionsHint"))
        }
        .sheet(isPresented: $isShowingHealth) { HealthAccessSheet() }
        // Back from the iPhone's settings with another answer.
        .onChange(of: scenePhase) { camera = AVCaptureDevice.authorizationStatus(for: .video) }
    }

    /// iOS asks once. After that only its own settings can change the answer.
    private var canChangeCamera: Bool { camera == .authorized || camera == .denied }

    private var cameraRow: some View {
        LabelRow(name: tr("settings.camera"), value: tr("settings.camera." + answer), opens: canChangeCamera)
            .accessibilityIdentifier("permissions.camera")
    }

    private var answer: String {
        switch camera {
        case .authorized: "allowed"
        case .notDetermined: "later"
        default: "denied"
        }
    }
}
