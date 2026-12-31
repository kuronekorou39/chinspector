import QuickLook
import RealityKit
import SwiftUI

struct HomeView: View {
    let store: ScanStore
    @AppStorage("keepsBoard") private var keepsBoard = true
    @AppStorage("keepsPhotos") private var keepsPhotos = true
    @State private var isCapturing = false
    @State private var preview: URL?
    @State private var deleteError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if ObjectCaptureSession.isSupported {
                        Button("撮影する", systemImage: "camera.viewfinder") { isCapturing = true }
                        Toggle("台紙や机も残す", isOn: $keepsBoard)
                        Toggle("元の写真も残す", isOn: $keepsPhotos)
                    } else {
                        Text("この端末は Object Capture に対応していません。")
                    }
                } footer: {
                    Text("台紙を残すと、その面を長さ0の基準にできます。写真を残すと、後から設定を変えて作り直せます。実験では両方オンのまま使います。")
                }

                Section("記録") {
                    if store.scans.isEmpty {
                        Text("まだありません").foregroundStyle(.secondary)
                    }
                    ForEach(store.scans) { scan in
                        Button { preview = scan.model } label: {
                            VStack(alignment: .leading) {
                                Text(scan.name)
                                Text("\(scan.date.formatted(date: .abbreviated, time: .shortened))・\(scan.bytes.formatted(.byteCount(style: .file)))・\(contents(of: scan))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                        .swipeActions {
                            Button("削除", role: .destructive) { delete(scan) }
                        }
                    }
                }

                Section {
                    LabeledContent("バージョン", value: Self.version)
                }
            }
            .navigationTitle("チンスペクター")
        }
        .fullScreenCover(isPresented: $isCapturing) {
            CaptureView(store: store, keepsBoard: keepsBoard, keepsPhotos: keepsPhotos)
        }
        .quickLookPreview($preview)
        .alert("削除できませんでした", isPresented: .constant(deleteError != nil)) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let number = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(number)(ビルド \(build))"
    }()

    private func contents(of scan: Scan) -> String {
        if scan.model == nil { return "写真だけ" }
        return scan.photos == nil ? "モデルだけ" : "モデルと写真"
    }

    private func delete(_ scan: Scan) {
        do { try store.delete(scan) } catch { deleteError = error.localizedDescription }
    }
}
