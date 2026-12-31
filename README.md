# chinspector

珍 + inspector。棒状の立体を iPhone で撮り、端末の中だけで3Dモデルにして、寸法の変化を記録する個人用アプリです。
英語圏の人には、あごの検査官に見えます。

## いまできること(0.1.4)

精度の実験に使う、撮影専用の最小版です。寸法の計算はまだ載せていません。

1. 対象の周りを回って撮る(Object Capture)
2. 端末の中で3Dモデル(USDZ)にする
3. 撮影秒数と枚数を名前に入れて、`scans` フォルダに保存する。元の写真は `photos` フォルダに残す(設定で消すこともできる)

動いたり大きさが変わったりする物のために、カメラの位置つきの動画も撮れます(ARKit)。
`videos/scan-日付-時刻/` に、動画 `video.mov` と、コマごとのカメラの位置 `camera.json` を保存します。
値の意味は [FrameRecorder.swift](App/Sources/FrameRecorder.swift) の `CameraTrack` にあります。

## データの扱い

- 通信する機能はありません。写真も動画も3Dモデルも端末の外へ送りません。
- 写真アプリには保存しません。iCloud や PC のバックアップにも入れません。端末をなくすと記録も消えます。
- 成人が自分自身を記録するためのものです。
- スキャンと計測の記録は `.gitignore` で除外し、このリポジトリには入れません。

## 入れ方

iOS 18 以上で、LiDAR のある iPhone(12 Pro 以降の Pro)が必要です。App Store では配っていません。

1. Actions の iOS Build から、最新の `chinspector-*.ipa` を落とします。
2. [Sideloadly](https://sideloadly.io/) で iPhone に入れます。

3Dモデル・写真・動画は、USB でつないだ PC の「Apple デバイス」アプリ(または iTunes)のファイル共有から取り出せます。

## 精度の実験

手順と合格ラインは [experiment/実験手順.md](experiment/実験手順.md)、計測と判定は `experiment/scan_test.py` にあります。

## 開発

手元に Mac は不要です。`project.yml` から XcodeGen で Xcode プロジェクトを作り、GitHub Actions でビルドします。
