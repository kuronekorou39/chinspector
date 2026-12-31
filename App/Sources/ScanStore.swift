import Foundation
import Observation

/// 1回の撮影。3D化に失敗した回は写真だけ、写真を残さない設定の回はモデルだけになる。
/// 動画で撮った回は、動画とカメラの位置(camera.json)を入れたフォルダだけになる。
struct Scan: Identifiable, Hashable {
    static let movieName = "video.mov"

    let id: String
    var model: URL?
    var photos: URL?
    var video: URL?
    var date = Date.distantPast
    var bytes = 0

    var name: String { model?.deletingPathExtension().lastPathComponent ?? id }
    var movie: URL? { video?.appending(path: Self.movieName) }
}

/// 3Dモデル、元の写真、動画の置き場所。端末の外へは送らず、iCloud や PC のバックアップにも入れない。
@MainActor
@Observable
final class ScanStore {
    private(set) var scans: [Scan] = []

    private let models = URL.documentsDirectory.appending(path: "scans", directoryHint: .isDirectory)
    private let photos = URL.documentsDirectory.appending(path: "photos", directoryHint: .isDirectory)
    private let videos = URL.documentsDirectory.appending(path: "videos", directoryHint: .isDirectory)

    init() {
        WorkFolder.removeAll()
        try? prepareFolders()
        reload()
    }

    /// 撮影1回分の識別名(scan-日付-時刻)。写真と動画のフォルダ名、モデルのファイル名の先頭に使う。
    func newID() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "scan-\(formatter.string(from: .now))"
    }

    /// 写真を残すときの保存先を作る。撮影中から直接ここに書くので、3D化の途中でアプリが落ちても写真は残る。
    func makePhotosFolder(id: String) throws -> URL {
        try prepareFolders()
        let folder = photos.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: Self.protection)
        return folder
    }

    /// できあがったモデルを保存する。撮影秒数と枚数は、後から見比べられるようファイル名に入れる。
    func save(_ model: URL, id: String, seconds: Int, shots: Int) throws -> URL {
        try prepareFolders()
        let url = models.appending(path: "\(id)-\(seconds)s-\(shots)p.usdz")
        try FileManager.default.moveItem(at: model, to: url)
        try FileManager.default.setAttributes(Self.protection, ofItemAtPath: url.path)
        return url
    }

    /// 撮り終えた動画のフォルダを、一時フォルダから移して保存する。
    func saveVideo(_ folder: URL, id: String) throws {
        try prepareFolders()
        try FileManager.default.moveItem(at: folder, to: videos.appending(path: id, directoryHint: .isDirectory))
    }

    func delete(_ scan: Scan) throws {
        defer { reload() }
        for url in [scan.model, scan.photos, scan.video].compactMap({ $0 }) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func reload() {
        var found: [String: Scan] = [:]
        for url in contents(of: models) where url.pathExtension == "usdz" {
            let id = url.lastPathComponent.split(separator: "-").prefix(3).joined(separator: "-")
            found[id, default: Scan(id: id)].model = url
        }
        for url in contents(of: photos) {
            found[url.lastPathComponent, default: Scan(id: url.lastPathComponent)].photos = url
        }
        for url in contents(of: videos) {
            found[url.lastPathComponent, default: Scan(id: url.lastPathComponent)].video = url
        }
        scans = found.values
            .map { scan in
                var scan = scan
                let files = [scan.model].compactMap { $0 } + [scan.photos, scan.video].compactMap { $0 }.flatMap(contents(of:))
                scan.bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
                scan.date = (try? (scan.model ?? scan.photos ?? scan.video)?.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                return scan
            }
            .sorted { $0.date > $1.date }
    }

    private static let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]

    private func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
    }

    private func prepareFolders() throws {
        for folder in [models, photos, videos] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: Self.protection)
            var url = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
    }
}

/// 1回の撮影で使う一時フォルダ。終わったら消す。
struct WorkFolder {
    private static let parent = URL.temporaryDirectory.appending(path: "work", directoryHint: .isDirectory)

    let root: URL
    let images: URL
    var checkpoints: URL { root.appending(path: "checkpoints", directoryHint: .isDirectory) }
    var model: URL { root.appending(path: "model.usdz") }

    /// - Parameter photos: 写真を残すときの保存先。nil なら写真も一時フォルダに置き、一緒に消す
    init(photos: URL?) throws {
        root = Self.parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        images = photos ?? root.appending(path: "images", directoryHint: .isDirectory)
        for folder in [images, checkpoints] {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// 前回の途中で終了した分が残らないよう、起動時に消す。
    static func removeAll() {
        try? FileManager.default.removeItem(at: parent)
    }
}
