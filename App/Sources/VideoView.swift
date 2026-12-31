import RealityKit
import SwiftUI

struct VideoView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: VideoModel

    init(store: ScanStore) {
        _model = State(initialValue: VideoModel(store: store))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .ready, .recording, .saving:
                if let view = model.view {
                    CameraLayout(hint: hint, cancel: model.cancel) {
                        CameraPreview(view: view)
                    } status: {
                        Text("\(model.seconds)秒")
                    } controls: {
                        controls
                    }
                } else {
                    ProgressView("カメラを準備しています")
                }
            case .finished(let track):
                OutcomeView.saved(summary(of: track))
            case .failed(let message):
                OutcomeView.failed(message)
            case .cancelled:
                Color.clear.onAppear { dismiss() }
            }
        }
        .task { await model.run() }
        .keepsScreenAwake()
        .sensoryFeedback(.impact, trigger: model.isReturning)
    }

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .ready:
            Button("撮影を始める") { model.startRecording() }
                .buttonStyle(.borderedProminent)
                .disabled(model.tracking != .normal)
        case .recording:
            Button("撮影を終える") { model.finishRecording() }
                .buttonStyle(.borderedProminent)
                .disabled(model.seconds < VideoModel.minimumSeconds)
        default:
            ProgressView("保存しています")
        }
    }

    private var hint: String? {
        if case .saving = model.phase { return nil }
        switch model.tracking {
        case .starting: return "スマホをゆっくり左右に動かして、周りを読み取らせてください"
        case .tooFast: return "動きが速すぎます"
        case .tooPlain: return "周りの手がかりが足りません。明るくして、背景に柄のある物を入れてください"
        case .normal: break
        }
        guard case .recording = model.phase else { return "対象と硬貨を画面に入れて、片側の端から始めてください" }
        return model.isReturning ? "同じ道を、ゆっくり戻ってください" : "反対側まで、ゆっくり半周してください"
    }

    private func summary(of track: CameraTrack) -> String {
        let length = "\(Int(track.seconds.rounded()))秒・\(track.frames.count)コマ・\(track.width)×\(track.height)"
        guard track.lostShare > 0 else { return length }
        let lost = track.lostShare.formatted(.percent.precision(.fractionLength(1)))
        return "\(length)\nカメラの位置を見失ったコマが\(lost)あります。多いときは撮り直してください。"
    }
}

private struct CameraPreview: UIViewRepresentable {
    let view: ARView

    func makeUIView(context: Context) -> ARView { view }
    func updateUIView(_ view: ARView, context: Context) {}
}
