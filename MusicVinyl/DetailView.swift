import SwiftUI
import UIKit

/// アルバム/プレイリスト詳細。背景はジャケットの色に染まり、
/// ジャケットと曲リスト（番号・お気に入り・再生時間）が並ぶ。
struct DetailView: View {
    @ObservedObject var spotify: SpotifyClient
    var item: LibraryItem
    var onBack: () -> Void
    /// 再生開始に成功した時。ContentViewが一拍置いて再生画面へ移る
    var onPlayStarted: () -> Void = {}
    /// 抜き出しアニメーション中は、飛んでいるジャケットと重ならないよう隠す
    var hideJacket: Bool = false
    /// ジャケットの実測フレーム（全体座標）の受け渡し先
    var jacketBox: FrameBox? = nil

    @State private var tracks: [TrackRow] = []
    @State private var liked: [String: Bool] = [:]
    @State private var loading = true
    @State private var background: Color = Color(white: 0.14)
    @State private var isLight = false
    /// 再生成功直後、表紙が左へ寄り、右側からレコード盤が滑り出る
    @State private var discOut = false

    /// 明るいジャケットでは黒文字、暗いジャケットでは白文字
    private var fg: Color { isLight ? .black : .white }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: isLight
                    ? [background, Color(white: 0.93), Color(white: 0.82)]
                    : [background, background.opacity(0.55), .black.opacity(0.85)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            GeometryReader { geo in
                if geo.size.width > 700 {
                    // 横向き: 左ジャケット / 右曲リスト
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 14) {
                            backButton
                            jacket(size: min(geo.size.width * 0.36, geo.size.height * 0.62), wide: true)
                            titleBlock
                            playButtons
                        }
                        .frame(width: geo.size.width * 0.38, alignment: .leading)
                        .zIndex(1)
                        trackList
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 10)
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            backButton
                            Spacer()
                        }
                        jacket(size: min(geo.size.width * 0.62, 300))
                            .padding(.top, 4)
                        titleBlock
                            .padding(.top, 16)
                        playButtons
                            .padding(.top, 12)
                        trackList
                            .padding(.top, 8)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 6)
                }
            }
        }
        .task(id: item.id) {
            loading = true
            tracks = await spotify.fetchTracks(of: item)
            liked = await spotify.fetchLikedFlags(trackIDs: tracks.map(\.id))
            loading = false
            await loadBackgroundColor()
        }
        .onChange(of: item.id) { _, _ in discOut = false }
    }

    private var backButton: some View {
        Button(action: {
            onBack()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 650_000_000)
                discOut = false
            }
        }) {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(fg)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }

    /// 表紙と、その後ろから右へ滑り出るレコード盤。
    /// 盤はZStackで表紙より先に置くので、左部分は表紙に隠れたまま出てくる。
    /// 盤の直径は表紙より小さいため、閉じている間は完全に見えない
    private func jacket(size: CGFloat, wide: Bool = false) -> some View {
        // 横向きは表紙が左端に寄っているため左移動は小さく、盤を大きく出す。
        // 縦向きは表紙を左へ寄せ、全体が画面内に収まるよう少し縮める
        let jacketShift = size * (wide ? 0.04 : 0.20)
        let discShift = size * (wide ? 0.42 : 0.27)
        let discDiameter = size * 0.94
        return ZStack {
            disc(diameter: discDiameter)
                .rotationEffect(.degrees(discOut ? -18 : 0))
                .offset(x: discOut ? discShift : 0)
            AsyncImage(url: item.imageURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ZStack {
                        Color(white: 0.2)
                        Image(systemName: "opticaldisc")
                            .font(.system(size: 44))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                // 光沢
                LinearGradient(colors: [.white.opacity(0.20), .clear, .clear],
                               startPoint: .topLeading, endPoint: .center)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            )
            .shadow(color: .black.opacity(0.55), radius: 26, x: 0, y: 16)
            .offset(x: discOut ? -jacketShift : 0)
        }
        .frame(width: size, height: size)
        .scaleEffect(discOut && !wide ? 0.92 : 1)
        .opacity(hideJacket ? 0 : 1)
        .background {
            if let jacketBox {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { jacketBox.frame = geo.frame(in: .global) }
                        .onChange(of: geo.frame(in: .global)) { _, newFrame in
                            jacketBox.frame = newFrame
                        }
                }
            }
        }
    }

    /// 滑り出るレコード盤。再生画面と同じ黒盤＋ジャケット画像のラベル
    private func disc(diameter: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color(white: 0.05))
            // 溝
            ForEach(0..<6, id: \.self) { i in
                Circle()
                    .strokeBorder(Color.white.opacity(i % 2 == 0 ? 0.10 : 0.05), lineWidth: 1)
                    .padding(diameter * (0.035 + CGFloat(i) * 0.038))
            }
            // ラベル
            Circle().fill(background)
                .frame(width: diameter * 0.46, height: diameter * 0.46)
            AsyncImage(url: item.imageURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Color.clear
                }
            }
            .frame(width: diameter * 0.37, height: diameter * 0.37)
            .clipShape(Circle())
            Circle().fill(Color(white: 0.9))
                .frame(width: diameter * 0.035, height: diameter * 0.035)
        }
        .frame(width: diameter, height: diameter)
    }

    private var titleBlock: some View {
        VStack(spacing: 3) {
            Text(item.name)
                .font(.title3.weight(.bold))
                .foregroundStyle(fg)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(item.subtitle)
                .font(.subheadline)
                .foregroundStyle(fg.opacity(0.65))
                .lineLimit(1)
            if let year = item.releaseYear {
                Text(year)
                    .font(.footnote)
                    .foregroundStyle(fg.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var playButtons: some View {
        HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await startPlay(offset: 0) }
            } label: {
                Text("再生")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .overlay(Capsule().strokeBorder(fg.opacity(0.55), lineWidth: 1.2))
            }
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                    await spotify.setShuffle(true)
                    await startPlay(offset: tracks.isEmpty ? 0 : Int.random(in: 0..<tracks.count))
                }
            } label: {
                Text("シャッフル再生")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .overlay(Capsule().strokeBorder(fg.opacity(0.55), lineWidth: 1.2))
            }
        }
        .buttonStyle(PressableStyle(scale: 0.97))
    }

    private var trackList: some View {
        ScrollView {
            if loading {
                ProgressView().tint(fg).padding(.top, 30)
            } else if tracks.isEmpty {
                Text("曲リストを取得できませんでした")
                    .font(.subheadline)
                    .foregroundStyle(fg.opacity(0.6))
                    .padding(.top, 30)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(tracks) { row in
                        trackRow(row)
                    }
                }
                .padding(.bottom, 96)
            }
        }
    }

    private func trackRow(_ row: TrackRow) -> some View {
        let isCurrent = spotify.track?.id == row.id
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await startPlay(offset: row.index) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(fg.opacity(0.85))
                    .opacity(liked[row.id] == true ? 1 : 0)
                    .frame(width: 14)
                if isCurrent {
                    Image(systemName: spotify.track?.isPlaying == true ? "waveform" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(fg)
                        .frame(width: 26)
                } else {
                    Text("\(row.index + 1)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(fg.opacity(0.55))
                        .frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .font(.subheadline.weight(isCurrent ? .bold : .regular))
                        .foregroundStyle(fg)
                        .lineLimit(1)
                    if item.kind == .playlist {
                        Text(row.artist)
                            .font(.caption)
                            .foregroundStyle(fg.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text(durationText(row.durationMs))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(fg.opacity(0.55))
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 8)
            .background(isCurrent ? fg.opacity(0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
    }

    /// 再生を開始し、成功したら表紙を左へ寄せて盤を滑り出させ、遷移を予約する。
    /// 失敗時（デバイスなしでSpotifyを開く場合を含む）は移らない
    private func startPlay(offset: Int) async {
        let ok = await spotify.playContext(item, offset: offset)
        guard ok else { return }
        withAnimation(.spring(response: 0.8, dampingFraction: 0.88)) {
            discOut = true
        }
        onPlayStarted()
    }

    private func durationText(_ ms: Int) -> String {
        let sec = ms / 1000
        return "\(sec / 60)'\(String(format: "%02d", sec % 60))\""
    }

    private func loadBackgroundColor() async {
        guard let url = item.imageURL,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data),
              let c = image.averageColor() else { return }
        let luminance = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b
        withAnimation(.easeOut(duration: 0.7)) {
            isLight = luminance > 0.62
            background = isLight
                ? Color(red: Double(min(1, c.r * 1.06)), green: Double(min(1, c.g * 1.06)), blue: Double(min(1, c.b * 1.06)))
                : Color(red: Double(c.r * 0.72), green: Double(c.g * 0.72), blue: Double(c.b * 0.72))
        }
    }
}

/// キュー画面。ジャケットと次に流れる曲、シャッフル/リピート。
struct QueueView: View {
    @ObservedObject var spotify: SpotifyClient
    var isActive: Bool = false
    var onBack: () -> Void

    @State private var rows: [QueueRow] = []
    @State private var loading = true

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
                .overlay {
                    if let artwork = spotify.artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 80)
                            .opacity(0.5)
                    }
                }
                .overlay { Color.black.opacity(0.45).ignoresSafeArea() }
                .clipped()

            VStack(spacing: 0) {
                HStack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                    }
                    Spacer()
                    Text("キュー")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            Task { await spotify.setShuffle(!spotify.shuffleOn) }
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(spotify.shuffleOn ? .black : .white)
                                .frame(width: 40, height: 40)
                                .background(spotify.shuffleOn ? Color.white : Color.white.opacity(0.14), in: Circle())
                        }
                        Button {
                            Task { await spotify.cycleRepeat() }
                        } label: {
                            Image(systemName: spotify.repeatMode == "track" ? "repeat.1" : "repeat")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(spotify.repeatMode == "off" ? .white : .black)
                                .frame(width: 40, height: 40)
                                .background(spotify.repeatMode == "off" ? Color.white.opacity(0.14) : Color.white, in: Circle())
                        }
                    }
                }
                .buttonStyle(PressableStyle())
                .animation(Motion.small, value: spotify.shuffleOn)
                .animation(Motion.small, value: spotify.repeatMode)
                .padding(.horizontal, 16)
                .padding(.top, 6)

                GeometryReader { geo in
                    HStack(alignment: .top, spacing: 22) {
                        if geo.size.width > 640, let artwork = spotify.artwork {
                            Image(uiImage: artwork)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width * 0.30, height: geo.size.width * 0.30)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .rotationEffect(.degrees(-2))
                                .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
                                .padding(.top, 26)
                        }
                        ScrollView {
                            if loading {
                                ProgressView().tint(.white).padding(.top, 40)
                            } else if rows.isEmpty {
                                Text("キューが空です")
                                    .foregroundStyle(.white.opacity(0.65))
                                    .padding(.top, 40)
                            } else {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 8) {
                                                if index == 0 {
                                                    Image(systemName: "waveform")
                                                        .font(.system(size: 12, weight: .semibold))
                                                        .foregroundStyle(.white)
                                                }
                                                Text(row.name)
                                                    .font(.body.weight(index == 0 ? .bold : .medium))
                                                    .foregroundStyle(.white.opacity(index == 0 ? 1 : 0.88))
                                                    .lineLimit(1)
                                            }
                                            Text(row.artist)
                                                .font(.footnote)
                                                .foregroundStyle(.white.opacity(0.55))
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 11)
                                        Divider().overlay(.white.opacity(0.10))
                                    }
                                }
                                .padding(.bottom, 96)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                }
            }
        }
        .task {
            if isActive { await reload() }
        }
        .onChange(of: isActive) { _, active in
            // 画面は保持されたままなので、開くたびに取り直す
            if active { Task { await reload() } }
        }
    }

    private func reload() async {
        loading = rows.isEmpty
        rows = await spotify.fetchQueue()
        loading = false
    }
}
