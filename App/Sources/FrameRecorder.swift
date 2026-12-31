import ARKit
import AVFoundation

/// 動画のコマごとの、カメラの位置と向き。`frames[i]` が動画の i 番目のコマに当たる。
/// 画素の座標と width・height は、縦向きに回す前(センサーの向きのまま)の画像でのもの。
struct CameraTrack: Encodable, Sendable {
    struct Frame: Encodable, Sendable {
        /// 動画の先頭からの秒数
        let time: Double
        /// カメラから部屋への変換。3行4列を行ごとに並べる。単位は m で、部屋は y が上。
        /// カメラは x が画像の右、y が画像の上、-z が奥。
        let pose: [Float]
        /// 焦点距離 fx, fy(画素)。ピント合わせで変わるので、コマごとに持つ
        let focal: [Float]
        /// 光軸の位置 cx, cy(画素)
        let center: [Float]
        /// 露光時間(秒)
        let exposure: Double
        /// false は、カメラの位置を見失っていて信用できないコマ
        let isTracked: Bool
    }

    let app: String
    let width: Int
    let height: Int
    var frames: [Frame] = []

    var seconds: Double { frames.last?.time ?? 0 }
    var lostShare: Double { Double(frames.count { !$0.isTracked }) / Double(max(frames.count, 1)) }
}

enum RecordingError: LocalizedError {
    case cannotWrite
    case interrupted
    case noFrames

    var errorDescription: String? {
        switch self {
        case .cannotWrite: "動画を書き込めませんでした。空き容量を確かめてください。"
        case .interrupted: "撮影が中断されました。撮影中は、ほかのアプリに切り替えないでください。"
        case .noFrames: "1コマも撮れませんでした。"
        }
    }
}

/// カメラの映像を受け取り、動画とカメラの位置を同じ順で書き出す。
/// 中の状態は `queue` の上だけで触るので、どこから呼んでもよい。
final class FrameRecorder: NSObject, ARSessionDelegate, @unchecked Sendable {
    enum Tracking: Sendable {
        case normal, starting, tooFast, tooPlain

        init(_ state: ARCamera.TrackingState) {
            switch state {
            case .normal: self = .normal
            case .limited(.excessiveMotion): self = .tooFast
            case .limited(.insufficientFeatures): self = .tooPlain
            default: self = .starting
            }
        }
    }

    enum Event: Sendable {
        case tracking(Tracking)
        case progress(seconds: Int)
        case saving
        case finished(CameraTrack)
        case failed(any Error)
    }

    /// 止め忘れたときに容量を使い切らないための上限(4K で約750MB)
    static let longestSeconds = 120

    let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private let queue = DispatchQueue(label: "com.rou39.chinspector.frames", qos: .userInitiated)
    private let folder: URL
    private var framesPerSecond = 0
    private var isRecording = false
    private var seconds = 0
    private var take: Take?

    /// - Parameter folder: 動画とカメラの位置の書き出し先
    init(folder: URL) {
        self.folder = folder
        (events, continuation) = AsyncStream.makeStream()
    }

    func start(_ session: ARSession) {
        let configuration = ARWorldTrackingConfiguration()
        // 輪郭を細かく読み取りたいので、使える端末では 4K で撮る
        if let format = ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution {
            configuration.videoFormat = format
        }
        let framesPerSecond = configuration.videoFormat.framesPerSecond
        queue.async { self.framesPerSecond = framesPerSecond }
        session.delegate = self
        session.delegateQueue = queue
        session.run(configuration)
    }

    func beginRecording() {
        queue.async { self.isRecording = true }
    }

    func endRecording() {
        queue.async { self.finish() }
    }

    /// 書きかけの動画を捨てて終える。保存し終えた後に呼んでも害はない。
    func close() {
        queue.async {
            self.discard()
            self.continuation.finish()
        }
    }

    // MARK: ARSessionDelegate(queue の上で呼ばれる)

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard isRecording else { return }
        do {
            if take == nil { take = try Take(folder: folder, first: frame, framesPerSecond: framesPerSecond) }
            try take?.append(frame)
            let now = Int(take?.track.seconds ?? 0)
            if now != seconds { continuation.yield(.progress(seconds: now)) }
            seconds = now
            if now >= Self.longestSeconds { finish() }
        } catch {
            fail(error)
        }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        continuation.yield(.tracking(Tracking(camera.trackingState)))
    }

    func session(_ session: ARSession, didFailWithError error: any Error) {
        fail(error)
    }

    func sessionWasInterrupted(_ session: ARSession) {
        if isRecording { fail(RecordingError.interrupted) }
    }

    // MARK: 終わり方

    private func finish() {
        guard isRecording else { return }
        isRecording = false
        guard let take else { return fail(RecordingError.noFrames) }
        continuation.yield(.saving)
        take.input.markAsFinished()
        take.writer.finishWriting {
            self.queue.async { self.writeTrack(of: take) }
        }
    }

    private func writeTrack(of take: Take) {
        do {
            guard take.writer.status == .completed else { throw take.writer.error ?? RecordingError.cannotWrite }
            try JSONEncoder().encode(take.track)
                .write(to: folder.appending(path: "camera.json"), options: .completeFileProtection)
            continuation.yield(.finished(take.track))
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: any Error) {
        discard()
        continuation.yield(.failed(error))
    }

    private func discard() {
        isRecording = false
        if let take, take.writer.status == .writing { take.writer.cancelWriting() }
        take = nil
    }
}

/// 書き出し中の動画1本。
private struct Take {
    /// 1画素あたりのビット数。圧縮で輪郭がにじまないよう、一般的な動画(0.1前後)より多めにする
    private static let bitsPerPixel = 0.2

    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    var track: CameraTrack

    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let startedAt: TimeInterval

    init(folder: URL, first frame: ARFrame, framesPerSecond: Int) throws {
        let width = CVPixelBufferGetWidth(frame.capturedImage)
        let height = CVPixelBufferGetHeight(frame.capturedImage)
        writer = try AVAssetWriter(outputURL: folder.appending(path: Scan.movieName), fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(Double(width * height * framesPerSecond) * Self.bitsPerPixel),
                AVVideoExpectedSourceFrameRateKey: framesPerSecond,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        // センサーの画像は横向きなので、再生するときに縦向きへ回す
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        startedAt = frame.timestamp
        track = CameraTrack(app: Bundle.main.displayVersion, width: width, height: height)

        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RecordingError.cannotWrite }
        writer.startSession(atSourceTime: .zero)
    }

    mutating func append(_ frame: ARFrame) throws {
        // 書き込みが追いつかないコマは、動画とカメラの位置の両方から抜く。片方だけ抜くと対応がずれる
        guard input.isReadyForMoreMediaData else { return }
        let time = frame.timestamp - startedAt
        guard adaptor.append(frame.capturedImage, withPresentationTime: CMTime(seconds: time, preferredTimescale: 60_000)) else {
            throw writer.error ?? RecordingError.cannotWrite
        }
        let camera = frame.camera
        let (pose, lens) = (camera.transform, camera.intrinsics)
        track.frames.append(CameraTrack.Frame(
            time: time,
            pose: (0..<3).flatMap { row in (0..<4).map { column in pose[column][row] } },
            focal: [lens[0][0], lens[1][1]],
            center: [lens[2][0], lens[2][1]],
            exposure: camera.exposureDuration,
            isTracked: FrameRecorder.Tracking(camera.trackingState) == .normal))
    }
}
