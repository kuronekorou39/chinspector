import SwiftUI

/// 3Dモデル用の撮影と動画の撮影で、同じ見た目にする部分。

enum CameraAccess {
    static let denied = "カメラが使えません。「設定」アプリでカメラを許可してください。"
}

/// カメラの映像の上に中止ボタンと状況、下に案内と操作ボタンを重ねる。
struct CameraLayout<Camera: View, Status: View, Controls: View>: View {
    let hint: String?
    let cancel: @MainActor () -> Void
    @ViewBuilder let camera: Camera
    @ViewBuilder let status: Status
    @ViewBuilder let controls: Controls

    var body: some View {
        camera
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                HStack {
                    Button("中止", action: cancel)
                    Spacer()
                    status.monospacedDigit()
                }
                .padding()
                .background(.ultraThinMaterial)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 12) {
                    if let hint { Text(hint).multilineTextAlignment(.center) }
                    controls
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(.ultraThinMaterial)
            }
    }
}

/// 撮影が終わったときの画面。
struct OutcomeView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let systemImage: String
    let message: String

    static func saved(_ message: String) -> OutcomeView {
        OutcomeView(title: "保存しました", systemImage: "checkmark.circle", message: message)
    }

    static func failed(_ message: String) -> OutcomeView {
        OutcomeView(title: "失敗しました", systemImage: "exclamationmark.triangle", message: message)
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button("閉じる") { dismiss() }.buttonStyle(.borderedProminent)
        }
    }
}

extension View {
    /// 開いている間、画面を自動で消さない。
    func keepsScreenAwake() -> some View {
        onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}
