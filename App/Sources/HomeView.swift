import QuickLook
import RealityKit
import SwiftUI

struct HomeView: View {
    let store: ScanStore
    @AppStorage("keepsBoard") private var keepsBoard = true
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
                    } else {
                        Text("この端末は Object Capture に対応していません。")
                    }
                } footer: {
                    Text("残すと、台紙の面を長さ0の基準にできます。実験ではオンのまま使います。")
                }

                Section("3Dモデル") {
                    if store.scans.isEmpty {
                        Text("まだありません").foregroundStyle(.secondary)
                    }
                    ForEach(store.scans) { scan in
                        Button { preview = scan.url } label: {
                            VStack(alignment: .leading) {
                                Text(scan.name)
                                Text("\(scan.date.formatted(date: .abbreviated, time: .shortened))・\(scan.bytes.formatted(.byteCount(style: .file)))")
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
            }
            .navigationTitle("チンスペクター")
        }
        .fullScreenCover(isPresented: $isCapturing) {
            CaptureView(store: store, keepsBoard: keepsBoard)
        }
        .quickLookPreview($preview)
        .alert("削除できませんでした", isPresented: .constant(deleteError != nil)) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func delete(_ scan: Scan) {
        do { try store.delete(scan) } catch { deleteError = error.localizedDescription }
    }
}
