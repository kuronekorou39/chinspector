import ARKit
import QuickLook
import RealityKit
import SwiftUI

struct HomeView: View {
    private enum Mode: Identifiable {
        case model, video
        var id: Self { self }
    }

    let store: ScanStore
    @AppStorage("keepsBoard") private var keepsBoard = true
    @AppStorage("keepsPhotos") private var keepsPhotos = true
    @State private var mode: Mode?
    @State private var preview: URL?
    @State private var deleteError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if ObjectCaptureSession.isSupported {
                        Button("3Dモデルを撮る", systemImage: "camera.viewfinder") { mode = .model }
                        Toggle("台紙や机も残す", isOn: $keepsBoard)
                        Toggle("元の写真も残す", isOn: $keepsPhotos)
                    } else {
                        Text("この端末は Object Capture に対応していません。")
                    }
                } footer: {
                    Text("台紙を残すと、その面を長さ0の基準にできます。写真を残すと、後から設定を変えて作り直せます。実験では両方オンのまま使います。")
                }

                Section {
                    if ARWorldTrackingConfiguration.isSupported {
                        Button("動画で撮る", systemImage: "video") { mode = .video }
                    } else {
                        Text("この端末は動画での撮影に対応していません。")
                    }
                } footer: {
                    Text("呼吸で動く物や、大きさが変わる物を、カメラの位置つきの動画で撮ります。3Dモデルと寸法はまだ作れません。音は録りません。")
                }

                Section("記録") {
                    if store.scans.isEmpty {
                        Text("まだありません").foregroundStyle(.secondary)
                    }
                    ForEach(store.scans) { scan in
                        Button { preview = scan.model ?? scan.movie } label: {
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
                    LabeledContent("バージョン", value: Bundle.main.displayVersion)
                }
            }
            .navigationTitle("チンスペクター")
        }
        .fullScreenCover(item: $mode) { mode in
            switch mode {
            case .model: CaptureView(store: store, keepsBoard: keepsBoard, keepsPhotos: keepsPhotos)
            case .video: VideoView(store: store)
            }
        }
        .quickLookPreview($preview)
        .alert("削除できませんでした", isPresented: .constant(deleteError != nil)) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func contents(of scan: Scan) -> String {
        if scan.video != nil { return "動画" }
        if scan.model == nil { return "写真だけ" }
        return scan.photos == nil ? "モデルだけ" : "モデルと写真"
    }

    private func delete(_ scan: Scan) {
        do { try store.delete(scan) } catch { deleteError = error.localizedDescription }
    }
}
