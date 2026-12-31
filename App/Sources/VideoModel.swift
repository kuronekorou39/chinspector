import ARKit
import AVFoundation
import Observation
import RealityKit

/// 動画の撮影 → 保存、の1回分。3Dモデルと寸法はまだ作らない。
@MainActor
@Observable
final class VideoModel {
    enum Phase {
        case ready
        case recording
        case saving
        case finished(CameraTrack)
        case failed(String)
        case cancelled
    }

    /// 半周にかける時間の目安。往復すると同じ角度を違う時刻に見るので、
    /// 角度による見え方の違いと、大きさの変化を区別できる
    static let legSeconds = 10
    static let minimumSeconds = legSeconds * 2

    private(set) var phase = Phase.ready
    private(set) var tracking = FrameRecorder.Tracking.starting
    private(set) var seconds = 0
    private(set) var view: ARView?

    /// 往路と復路のどちらにいるか。目安の時間ごとに切り替わる
    var isReturning: Bool { !(seconds / Self.legSeconds).isMultiple(of: 2) }

    private let store: ScanStore
    private var recorder: FrameRecorder?

    init(store: ScanStore) {
        self.store = store
    }

    func run() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            phase = .failed(CameraAccess.denied)
            return
        }
        defer { store.reload() }
        do {
            let id = store.newID()
            let work = try WorkFolder(photos: nil)
            defer { work.remove() }
            let track = try await record(into: work.images)
            try store.saveVideo(work.images, id: id)
            phase = .finished(track)
        } catch {
            phase = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
        }
    }

    func startRecording() {
        phase = .recording
        recorder?.beginRecording()
    }

    func finishRecording() {
        recorder?.endRecording()
    }

    func cancel() {
        recorder?.close()
    }

    private func record(into folder: URL) async throws -> CameraTrack {
        let recorder = FrameRecorder(folder: folder)
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        recorder.start(view.session)
        self.recorder = recorder
        self.view = view
        defer {
            view.session.pause()
            recorder.close()
            self.view = nil
            self.recorder = nil
        }

        for await event in recorder.events {
            switch event {
            case .tracking(let tracking): self.tracking = tracking
            case .progress(let seconds): self.seconds = seconds
            case .saving: phase = .saving
            case .finished(let track): return track
            case .failed(let error): throw error
            }
        }
        throw CancellationError()
    }
}
