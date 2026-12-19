# MusicVinyl

Spotifyで再生中の曲を、レコードプレーヤーの姿で眺めるための自作IPA。
MusicRainの姉妹アプリで、Spotify連携の仕組みは共通。

## できること

- 再生に合わせて盤が回り、針（トーンアーム）が外周から内周へ進む
- 再生開始はスピンアップ、一時停止は惰性でスピンダウン＋針が少し浮く
- 曲が変わると針が一度浮いて外周へ戻る、曲がなければアームレストへ戻る
- 盤タップで再生/一時停止、盤を回すとスクラッチでシーク（1回転=15秒）
- ジャケットは盤の後ろに立てかけ表示、タップで前に出る
- 盤デザイン: ブラック / クリア / カラー（ジャケット色）/ ピクチャー（ジャケット全面）
- 回転速度: ゆっくり / 33⅓ rpm / 45 rpm
- 同期歌詞1行＋次の行（LRCLIB）、次の曲表示、お気に入り、シークバー

## Spotify接続

- Client IDはMusicRainと同じものがそのまま使える
- Redirect URIもMusicRain用の `glassrain://callback` を流用するので、
  Spotifyダッシュボード側の登録変更は不要
- 認証はPKCE方式、トークンはKeychain保存。アプリ作成にはSpotify Premiumが必要

## ビルド

GitHub Actions（macos-26）で未署名IPAをビルドし、成果物 `MusicVinyl-ipa` を
LiveContainerに取り込む。
