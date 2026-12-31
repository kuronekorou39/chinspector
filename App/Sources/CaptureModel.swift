import AVFoundation
import Foundation
import Observation
import RealityKit
import SwiftUI // ObjectCaptureSession は RealityKit と SwiftUI の両方を読み込むと使える

/// 撮影 → 端末内で3D化 → 保存、の1回分。
@MainActor
@Observable
final class CaptureModel {
    enum Phase {
        case capturing
        case reconstructing(Double)
        case finished(URL)
        case failed(String)
        case cancelled
    }

    /// これより少ない枚数では3D化が失敗しやすいので、撮影を終えられないようにする
    static let minimumShots = 20

    private(set) var phase = Phase.capturing
    private(set) var session: ObjectCaptureSession?
    private(set) var startedAt: Date?

    let keepsPhotos: Bool

    private let store: ScanStore
    private let keepsBoard: Bool
    private var seconds = 0
    private var shots = 0
    private var photogrammetry: PhotogrammetrySession?
    private var isCancelled = false

    /// - Parameters:
    ///   - keepsBoard: 台紙や机も3Dモデルに残すか。残すと、その面を根元の基準にできる
    ///   - keepsPhotos: 元の写真を残すか。残すと、後から設定を変えて作り直せる
    init(store: ScanStore, keepsBoard: Bool, keepsPhotos: Bool) {
        self.store = store
        self.keepsBoard = keepsBoard
        self.keepsPhotos = keepsPhotos
    }

    func run() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            phase = .failed("カメラが使えません。「設定」アプリでカメラを許可してください。")
            return
        }
        defer { store.reload() }
        do {
            let id = store.newID()
            let photos = keepsPhotos ? try store.makePhotosFolder(id: id) : nil
            let work = try WorkFolder(photos: photos)
            defer { work.remove() }
            do {
                try await capture(into: work)
            } catch {
                // 撮り終えていない写真は、残しても使えないので消す
                if let photos { try? FileManager.default.removeItem(at: photos) }
                throw error
            }
            phase = .reconstructing(0)
            try await reconstruct(from: work)
            phase = .finished(try store.save(work.model, id: id, seconds: seconds, shots: shots))
        } catch {
            phase = isCancelled || error is CancellationError ? .cancelled : .failed(error.localizedDescription)
        }
    }

    func startCapturing() {
        startedAt = .now
        session?.startCapturing()
    }

    func finishCapturing() {
        seconds = Int(Date.now.timeIntervalSince(startedAt ?? .now).rounded())
        shots = session?.numberOfShotsTaken ?? 0
        session?.finish()
    }

    func cancel() {
        isCancelled = true
        session?.cancel()
        photogrammetry?.cancel()
    }

    private func capture(into work: WorkFolder) async throws {
        let session = ObjectCaptureSession()
        var configuration = ObjectCaptureSession.Configuration()
        configuration.checkpointDirectory = work.checkpoints
        session.start(imagesDirectory: work.images, configuration: configuration)
        self.session = session
        // 3D化はメモリを多く使うので、始める前に撮影側を手放す
        defer { self.session = nil }

        for await state in session.stateUpdates {
            switch state {
            case .completed: return
            case .failed(let error): throw error
            default: break
            }
        }
        throw CancellationError()
    }

    private func reconstruct(from work: WorkFolder) async throws {
        var configuration = PhotogrammetrySession.Configuration()
        configuration.checkpointDirectory = work.checkpoints
        // 台紙を残すときも、撮影時に合わせた枠の外は捨てる。枠を無視すると机の上が丸ごと入り、
        // 面の上限(約25,000)の9割が周りの物に使われて、対象が粗くなる
        configuration.isObjectMaskingEnabled = !keepsBoard
        let session = try PhotogrammetrySession(input: work.images, configuration: configuration)
        photogrammetry = session
        defer { photogrammetry = nil }

        // iOS で使える品質は .reduced だけ
        try session.process(requests: [.modelFile(url: work.model, detail: .reduced, geometry: nil)])
        for try await output in session.outputs {
            switch output {
            case .requestProgress(_, fractionComplete: let fraction): phase = .reconstructing(fraction)
            case .requestError(_, let error): throw error
            case .processingCancelled: throw CancellationError()
            case .processingComplete: return
            default: break
            }
        }
        throw CancellationError()
    }
}
