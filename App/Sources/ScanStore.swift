import Foundation
import Observation

struct Scan: Identifiable, Hashable {
    let url: URL
    let date: Date
    let bytes: Int

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// 3Dモデルの置き場所。端末の外へは送らず、iCloud や PC のバックアップにも入れない。
@MainActor
@Observable
final class ScanStore {
    private(set) var scans: [Scan] = []

    private let folder = URL.documentsDirectory.appending(path: "scans", directoryHint: .isDirectory)

    init() {
        WorkFolder.removeAll()
        try? prepareFolder()
        reload()
    }

    /// できあがったモデルを保存する。撮影秒数と枚数は、後から見比べられるようファイル名に入れる。
    func save(_ model: URL, seconds: Int, shots: Int) throws -> URL {
        try prepareFolder()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appending(path: "scan-\(formatter.string(from: .now))-\(seconds)s-\(shots)p.usdz")
        try FileManager.default.moveItem(at: model, to: url)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        reload()
        return url
    }

    func delete(_ scan: Scan) throws {
        try FileManager.default.removeItem(at: scan.url)
        reload()
    }

    func reload() {
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        scans = files
            .filter { $0.pathExtension == "usdz" }
            .map { url in
                let values = try? url.resourceValues(forKeys: keys)
                return Scan(url: url, date: values?.creationDate ?? .distantPast, bytes: values?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date }
    }

    private func prepareFolder() throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

/// 1回の撮影で使う一時フォルダ。元の写真はここにだけ置き、3D化が終わったら消す。
struct WorkFolder {
    private static let parent = URL.temporaryDirectory.appending(path: "work", directoryHint: .isDirectory)

    let root: URL
    var images: URL { root.appending(path: "images", directoryHint: .isDirectory) }
    var checkpoints: URL { root.appending(path: "checkpoints", directoryHint: .isDirectory) }
    var model: URL { root.appending(path: "model.usdz") }

    init() throws {
        root = Self.parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        for folder in [images, checkpoints] {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// 前回の途中で終了した分の写真が残らないよう、起動時に消す。
    static func removeAll() {
        try? FileManager.default.removeItem(at: parent)
    }
}
