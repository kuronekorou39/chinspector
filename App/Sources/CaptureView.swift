import RealityKit
import SwiftUI

struct CaptureView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: CaptureModel

    init(store: ScanStore, keepsBoard: Bool, keepsPhotos: Bool) {
        _model = State(initialValue: CaptureModel(store: store, keepsBoard: keepsBoard, keepsPhotos: keepsPhotos))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .capturing:
                if let session = model.session {
                    CameraScreen(model: model, session: session)
                } else {
                    ProgressView("カメラを準備しています")
                }
            case .reconstructing(let fraction):
                VStack(spacing: 24) {
                    ProgressView(value: fraction) { Text("端末の中で3Dモデルを作っています") }
                    Text("終わるまで、画面を開いたままにしてください。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("中止", role: .destructive) { model.cancel() }
                }
                .padding(32)
            case .finished(let url):
                ContentUnavailableView {
                    Label("保存しました", systemImage: "checkmark.circle")
                } description: {
                    Text("\(url.lastPathComponent)\n\(model.keepsPhotos ? "元の写真も残しました。" : "元の写真は消しました。")")
                } actions: {
                    Button("閉じる") { dismiss() }.buttonStyle(.borderedProminent)
                }
            case .failed(let message):
                ContentUnavailableView {
                    Label("失敗しました", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("\(message)\n実験では、この回も失敗として記録してください。")
                } actions: {
                    Button("閉じる") { dismiss() }.buttonStyle(.borderedProminent)
                }
            case .cancelled:
                Color.clear.onAppear { dismiss() }
            }
        }
        .task { await model.run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

private struct CameraScreen: View {
    let model: CaptureModel
    let session: ObjectCaptureSession
    @State private var detectionFailed = false

    var body: some View {
        ObjectCaptureView(session: session)
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                HStack {
                    Button("中止") { model.cancel() }
                    Spacer()
                    if let startedAt = model.startedAt {
                        Text(startedAt, style: .timer).monospacedDigit()
                        Text("\(session.numberOfShotsTaken)枚").monospacedDigit()
                    }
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

    @ViewBuilder
    private var controls: some View {
        switch session.state {
        case .ready:
            Button("枠を合わせる") { detectionFailed = !session.startDetecting() }
                .buttonStyle(.borderedProminent)
        case .detecting:
            HStack {
                Button("やり直す") { _ = session.resetDetection() }.buttonStyle(.bordered)
                Button("撮影を始める") { model.startCapturing() }.buttonStyle(.borderedProminent)
            }
        case .capturing:
            HStack {
                if session.userCompletedScanPass {
                    Button("高さを変えてもう1周") { session.beginNewScanPass() }.buttonStyle(.bordered)
                }
                Button("撮影を終える") { model.finishCapturing() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.numberOfShotsTaken < CaptureModel.minimumShots)
            }
        default:
            ProgressView()
        }
    }

    private var hint: String? {
        let feedback = session.feedback
        if feedback.contains(.environmentTooDark) { return "暗すぎます。明るくしてください" }
        if feedback.contains(.movingTooFast) { return "動きが速すぎます" }
        if feedback.contains(.objectTooClose) { return "近すぎます。少し離れてください" }
        if feedback.contains(.objectTooFar) { return "遠すぎます。少し近づいてください" }
        if feedback.contains(.outOfFieldOfView) { return "対象が画面から外れています" }
        if feedback.contains(.environmentLowLight) { return "少し暗めです" }
        switch session.state {
        case .ready: return detectionFailed ? "見つかりませんでした。対象を中央に入れて、もう一度" : "対象を画面の中央に入れてください"
        case .detecting: return "対象の周りに台が5cmほど入る大きさに、枠を調整します"
        case .capturing where session.userCompletedScanPass:
            return "1周できました。高さを変えてもう1周するか、撮影を終えてください"
        case .capturing: return "ゆっくり周りを回ってください(目標 60秒以内)"
        default: return nil
        }
    }
}
