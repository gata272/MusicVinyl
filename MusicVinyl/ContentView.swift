import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var spotify = SpotifyClient()
    @StateObject private var lyrics = LyricsClient()
    @StateObject private var engine = SpinEngine()

    @AppStorage("discStyle") private var discStyleRaw = DiscStyle.auto.rawValue
    @AppStorage("spinSpeed") private var spinSpeed = 200.0 // 度/秒（33⅓rpm）
    @AppStorage("showLyrics") private var showLyrics = true
    @AppStorage("showJacket") private var showJacket = true

    @State private var jacketFront = false
    @State private var showSettings = false
    @State private var showFullLyrics = false
    @State private var seekDragFraction: Double?

    enum Screen { case player, library, detail, queue }

    /// 画面の深さ。深くなる遷移は入り（丁寧）、浅くなる遷移は出（速く）。
    private func depth(_ s: Screen) -> Int {
        switch s {
        case .player: return 0
        case .library: return 1
        case .detail: return 2
        case .queue: return 3
        }
    }

    private func go(to next: Screen) {
        // 抜き出し遷移を通らない画面移動では、棚の沈み込みを残さない
        if pull == nil {
            pulledKey = nil
            pullFadeOthers = false
            detailJacketHidden = false
            if next != .detail { pullSource = nil }
        }
        let anim = depth(next) > depth(screen) ? Motion.screenIn : Motion.screenOut
        withAnimation(anim) { screen = next }
    }
    @State private var screen: Screen = .player
    @State private var queueReturn: Screen = .player
    @State private var selectedItem: LibraryItem?

    // MARK: - 棚から抜き出す遷移
    /// 飛んでいるジャケットの状態。nil のときは通常遷移。
    struct PullFlight {
        var item: LibraryItem
        var frame: CGRect // 全体座標（常に正方形。寝ている時は回転で潰れて見える）
        var cornerRadius: CGFloat
        var shadowRadius: CGFloat
        var rotation: Double // 棚では表紙の向き（90°=横向き、0°=上下が合う）。グリッドでは平面内の傾き
        var tiltX: Double // X軸回転。棚では寝た状態(-82°)から正面(0°)へ回る
        var tiltY: Double // Y軸回転。グリッドでの向き合わせ用
        var isShelf: Bool
    }
    @State private var pull: PullFlight?
    @State private var pullDim: Double = 0
    @State private var pulledKey: String?
    /// 周囲と文字を消すかどうか。戻りでは主役より先に周囲を戻す
    @State private var pullFadeOthers = false
    @State private var detailJacketHidden = false
    @State private var pullGeneration = 0
    /// 戻る時に収まる元の位置
    @State private var pullSource: (item: LibraryItem, frame: CGRect, isShelf: Bool)?
    @State private var detailJacketBox = FrameBox()

    private var discStyle: DiscStyle { DiscStyle(rawValue: discStyleRaw) ?? .auto }

    var body: some View {
        // 全画面を画面サイズに固定する。隠れた画面（ライブラリ等の
        // スクロール部分）がレイアウトを押し広げて全体が見切れるのを防ぐ。
        GeometryReader { geo in
            ZStack {
                playerScreen
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(screen == .player ? 1 : 0)
                    .scaleEffect(screen == .player ? 1 : 0.985)
                    .allowsHitTesting(screen == .player)

                LibraryView(spotify: spotify, onSelect: { item, frame, isShelf in
                    pullOut(item: item, sourceFrame: frame, isShelf: isShelf)
                }, onOpenSettings: { showSettings = true }, pulledKey: pulledKey, fadeOthers: pullFadeOthers)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .opacity(screen == .library ? 1 : 0)
                .offset(y: screen == .library || pull != nil ? 0 : 14)
                .allowsHitTesting(screen == .library)

                // 抜き出し中は背景を暗く落とし、ジャケットだけを主役にする
                Color.black
                    .opacity(pullDim)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)

                if let selectedItem {
                    DetailView(spotify: spotify, item: selectedItem, onBack: {
                        returnToShelf()
                    }, hideJacket: detailJacketHidden, jacketBox: detailJacketBox)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(screen == .detail ? 1 : 0)
                    // 抜き出し中は変形を止め、ジャケット位置を実測どおりに保つ
                    .scaleEffect(screen == .detail || pull != nil ? 1 : 0.96)
                    .offset(y: screen == .detail || pull != nil ? 0 : 18)
                    .allowsHitTesting(screen == .detail)
                }

                QueueView(spotify: spotify, isActive: screen == .queue) {
                    go(to: queueReturn)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .opacity(screen == .queue ? 1 : 0)
                .offset(y: screen == .queue ? 0 : 28)
                .allowsHitTesting(screen == .queue)

                if screen != .player {
                    VStack {
                        Spacer()
                        miniPlayer
                            .padding(.horizontal, 18)
                            .padding(.bottom, 14)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .opacity(pull == nil ? 1 : 0)
                    .animation(.easeOut(duration: 0.25), value: pull == nil)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity)
                            .animation(Motion.screenIn.delay(0.06)),
                        removal: .move(edge: .bottom).combined(with: .opacity)
                            .animation(Motion.screenOut)
                    ))
                }

                // 棚から抜き出されて飛ぶジャケット（主役）。
                // 棚の中では背表紙は表紙の横の端（左辺）に付いている。
                // その位置関係を剛体として固定し、表紙の下端が左側にある
                // 横向きの状態から回転して、上下が画面と合う向きに収まる。
                // 最終状態では背表紙は表紙の左辺にある。
                if let pull {
                    let origin = geo.frame(in: .global).origin
                    let side = pull.frame.width
                    // 背表紙の見える厚みは傾きで決まる。正面では細い左辺になる
                    let spineH = max(2, 20 * abs(sin(pull.tiltX * .pi / 180)))
                    let faceHalf = side / 2 * abs(cos(pull.tiltX * .pi / 180))
                    // 棚: 背表紙は表紙の左辺に付いたまま回る。
                    // 左辺の中点の投影位置・辺の向き・辺の投影長に
                    // 背表紙の帯を一致させる（剛体として付け替わらない）。
                    let orientRad = pull.rotation * .pi / 180
                    let tiltRad = pull.tiltX * .pi / 180
                    // 左辺中点の方向（表紙の向き回転→寝かせの潰れ）
                    let edgeVecX = -cos(orientRad)
                    let edgeVecY = -sin(orientRad) * cos(tiltRad)
                    let edgeDist = side / 2 * sqrt(edgeVecX * edgeVecX + edgeVecY * edgeVecY)
                    let spineAngle = atan2(edgeVecY, edgeVecX)
                    let spineDist = edgeDist + spineH / 2 - 1
                    // 左辺の向き（帯の長軸）と投影長
                    let edgeDirX = -sin(orientRad)
                    let edgeDirY = cos(orientRad) * cos(tiltRad)
                    let spineRotation = atan2(edgeDirY, edgeDirX) * 180 / .pi - 90
                    let spineLength = side * 1.02
                        * sqrt(edgeDirX * edgeDirX + edgeDirY * edgeDirY)
                    ZStack {
                        if pull.isShelf {
                            // 背表紙（表紙の左辺に付いた厚みの面）。
                            // 帯自体も表紙と一緒に回転し、付け替わらない。
                            ZStack {
                                LinearGradient(colors: [Color(white: 0.32), Color(white: 0.10)],
                                               startPoint: .leading, endPoint: .trailing)
                                if spineH > 7 {
                                    Text(pull.item.name)
                                        .font(.system(size: 10, weight: .bold))
                                        .lineLimit(1)
                                        .foregroundStyle(.white.opacity(0.9))
                                        .fixedSize()
                                        .rotationEffect(.degrees(-90))
                                }
                            }
                            .frame(width: spineH, height: spineLength)
                            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                            )
                            .rotationEffect(.degrees(spineRotation))
                            .offset(x: spineDist * cos(spineAngle),
                                    y: spineDist * sin(spineAngle))
                            .zIndex(1)
                        } else {
                            // グリッド: 従来どおり下辺の厚み
                            ZStack {
                                LinearGradient(colors: [Color(white: 0.32), Color(white: 0.10)],
                                               startPoint: .top, endPoint: .bottom)
                                if spineH > 7 {
                                    Text(pull.item.name)
                                        .font(.system(size: 10, weight: .bold))
                                        .lineLimit(1)
                                        .foregroundStyle(.white.opacity(0.9))
                                        .padding(.horizontal, 14)
                                }
                            }
                            .frame(width: side * 1.02, height: spineH)
                            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                            )
                            .offset(y: faceHalf + spineH / 2 - 1)
                            .zIndex(1)
                        }

                        // ジャケット面。棚では絵柄自体が横向き（下端が左）から
                        // 回転して上下が合う。背表紙との関係は変わらない。
                        AsyncImage(url: pull.item.imageURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                ZStack {
                                    Color(white: 0.2)
                                    Image(systemName: "opticaldisc")
                                        .foregroundStyle(.white.opacity(0.4))
                                }
                            }
                        }
                        .frame(width: side, height: side)
                        .clipped()
                        .overlay(
                            LinearGradient(colors: [.white.opacity(0.20), .clear, .clear],
                                           startPoint: .topLeading, endPoint: .center)
                        )
                        // 寝ている間は面が暗く、正面を向くにつれて明るくなる
                        .overlay(Color.black.opacity(0.38 * abs(sin(pull.tiltX * .pi / 180))))
                        .clipShape(RoundedRectangle(cornerRadius: pull.cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: pull.cornerRadius, style: .continuous)
                                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                        )
                        .rotationEffect(.degrees(pull.isShelf ? pull.rotation : 0))
                        .rotation3DEffect(.degrees(pull.tiltX), axis: (x: 1, y: 0, z: 0),
                                          anchor: .center, perspective: 0.35)
                        .rotation3DEffect(.degrees(pull.tiltY), axis: (x: 0, y: 1, z: 0),
                                          anchor: .center, perspective: 0.35)
                    }
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.55), radius: pull.shadowRadius,
                            y: pull.shadowRadius * 0.55)
                    .rotationEffect(.degrees(pull.isShelf ? 0 : pull.rotation))
                    .position(x: pull.frame.midX - origin.x,
                              y: pull.frame.midY - origin.y)
                    .allowsHitTesting(false)
                    .zIndex(10)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .onAppear {
            engine.targetDegreesPerSecond = spinSpeed
            engine.start()
            engine.update(track: spotify.track)
            spotify.startPolling()
        }
        .onDisappear {
            engine.stop()
            spotify.stopPolling()
        }
        .onChange(of: spotify.track) { _, newTrack in
            engine.update(track: newTrack)
            Task { await lyrics.trackChanged(newTrack) }
        }
        .onChange(of: spinSpeed) { _, newValue in
            engine.targetDegreesPerSecond = newValue
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            engine.start()
            spotify.startPolling()
            Task { await spotify.retryPendingPlay() }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(
                spotify: spotify,
                discStyleRaw: $discStyleRaw,
                spinSpeed: $spinSpeed,
                showLyrics: $showLyrics,
                showJacket: $showJacket
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showFullLyrics) {
            FullLyricsView(spotify: spotify, lyrics: lyrics)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - ミニプレイヤー（ライブラリ/詳細/キューで下部に常駐）

    private var miniPlayer: some View {
        HStack(spacing: 12) {
            Button {
                go(to: .player)
            } label: {
                HStack(spacing: 12) {
                    Group {
                        if let artwork = spotify.artwork {
                            Image(uiImage: artwork).resizable().scaledToFill()
                        } else {
                            ZStack {
                                Color(white: 0.2)
                                Image(systemName: "opticaldisc").foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .frame(width: 42, height: 42)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(spotify.track?.title ?? "再生中の曲がありません")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(spotify.track?.artist ?? spotify.status)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))

            Button(action: togglePlayPause) {
                Image(systemName: spotify.track?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(PressableStyle())
            Button {
                queueReturn = screen
                go(to: .queue)
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 40, height: 44)
            }
            .buttonStyle(PressableStyle())
        }
        .animation(Motion.small, value: spotify.track?.isPlaying)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }

    // MARK: - 再生画面

    private var playerScreen: some View {
        ZStack {
            background
            GeometryReader { geo in
                // GeometryReaderが画面より大きい幅を返す環境でも
                // 見切れないよう、レイアウト幅に上限を付けて各行の幅を固定する。
                let layoutWidth = geo.size.width >= 700
                    ? min(geo.size.width, 640)
                    : geo.size.width
                let rowWidth = layoutWidth - 44
                let compact = geo.size.height < 520
                let infoHeight: CGFloat = compact ? 92 : 142
                let reserved: CGFloat = 48 + infoHeight + 54 + 112 + 20
                let side = max(170, min(layoutWidth - 40, geo.size.height - reserved))
                VStack(spacing: 0) {
                    topBar
                        .frame(width: rowWidth)
                        .layoutPriority(1)
                    TurntableView(
                        engine: engine,
                        artwork: spotify.artwork,
                        artworkAverage: spotify.artworkAverage,
                        discStyle: discStyle,
                        trackTitle: spotify.track?.title ?? "",
                        trackArtist: spotify.track?.artist ?? "",
                        albumName: spotify.track?.albumName ?? "",
                        patternSeed: Self.seed(for: spotify.track?.id ?? ""),
                        showJacket: showJacket,
                        jacketFront: $jacketFront,
                        onTapDisc: togglePlayPause,
                        onScrub: scrubSeek,
                        onNeedleDrop: dropNeedle,
                        onNeedleLift: liftNeedle
                    )
                    .frame(width: side, height: side)
                    Spacer(minLength: 4)
                    trackInfo(compact: compact)
                        .frame(width: rowWidth, height: infoHeight, alignment: .topLeading)
                        .clipped()
                    progressBar
                        .frame(width: rowWidth)
                    controls
                        .frame(width: rowWidth)
                        .padding(.bottom, 14)
                        .layoutPriority(1)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    /// 曲IDから決定的な種を作る（同じ曲では同じ模様）
    static func seed(for id: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    // MARK: - 背景

    private var background: some View {
        // 画像をZStackに直接置くと、ジャケットの元サイズが
        // レイアウト全体を押し広げて見切れる。overlayで重ねる。
        Color.black
            .ignoresSafeArea()
            .overlay {
                if let artwork = spotify.artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 70)
                        .opacity(0.55)
                        .id(spotify.track?.id ?? "")
                        .transition(.opacity)
                }
            }
            .overlay {
                LinearGradient(
                    colors: [.black.opacity(0.25), .black.opacity(0.72)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            }
            .clipped()
            .animation(Motion.ambient, value: spotify.track?.id)
    }

    // MARK: - 上部バー

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                go(to: .library)
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
            VStack(alignment: .leading, spacing: 1) {
                Text("MusicVinyl")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(spotify.status)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            if showJacket {
                Button {
                    jacketFront.toggle()
                } label: {
                    Image(systemName: jacketFront ? "opticaldisc" : "square.stack")
                        .font(.system(size: 17, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
            }
            trackMenu
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    // MARK: - 曲情報と歌詞

    private func trackInfo(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let track = spotify.track {
                Text(track.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(track.artist + (track.albumName.isEmpty ? "" : " — \(track.albumName)"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                if showLyrics && !compact {
                    lyricLine(track: track)
                        .contentShape(Rectangle())
                        .onTapGesture { showFullLyrics = true }
                }
                if !compact, let next = spotify.nextTrackTitle {
                    Text("次: \(next)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            } else if spotify.isConnected {
                Text("再生中の曲がありません")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Spotifyで再生を始めると、針が落ちて盤が回ります")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                Text("Spotify未接続")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("右上の歯車から、MusicRainと同じClient IDで接続できます")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
        .id(spotify.track?.id ?? "none")
        .transition(.opacity.combined(with: .offset(y: 5)))
        .animation(Motion.small, value: spotify.track?.id)
    }

    private func lyricLine(track: TrackInfo) -> some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { context in
            let progress = track.interpolatedProgressMs(now: context.date)
            Group {
                if lyrics.trackID == track.id,
                   let index = lyrics.currentIndex(progressMs: progress),
                   case .synced(let lines) = lyrics.state {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(lines[index].text.isEmpty ? "♪" : lines[index].text)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                        if index + 1 < lines.count {
                            Text(lines[index + 1].text)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                        }
                    }
                } else {
                    // 高さを固定してレイアウトを揺らさない
                    VStack(alignment: .leading, spacing: 1) {
                        Text(" ").font(.body.weight(.medium))
                        Text(" ").font(.footnote)
                    }
                }
            }
            .padding(.top, 6)
            .animation(Motion.small, value: lyrics.currentIndex(progressMs: progress))
        }
    }

    // MARK: - プログレス

    private var progressBar: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let track = spotify.track
            let duration = track?.durationMs ?? 0
            let progress = track?.interpolatedProgressMs(now: context.date) ?? 0
            let fraction = seekDragFraction
                ?? (duration > 0 ? Double(progress) / Double(duration) : 0)
            VStack(spacing: 5) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(.white)
                            .frame(width: geo.size.width * fraction)
                        Circle().fill(.white)
                            .frame(width: 13, height: 13)
                            .offset(x: geo.size.width * fraction - 6.5)
                            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    }
                    .frame(height: 5)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                seekDragFraction = min(1, max(0, value.location.x / geo.size.width))
                            }
                            .onEnded { _ in
                                if let f = seekDragFraction, duration > 0 {
                                    Task { await spotify.seek(positionMs: Int(f * Double(duration))) }
                                }
                                seekDragFraction = nil
                            }
                    )
                }
                .frame(height: 26)
                HStack {
                    Text(timeText(ms: Int(fraction * Double(duration))))
                    Spacer()
                    Text("-" + timeText(ms: max(0, duration - Int(fraction * Double(duration)))))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private func timeText(ms: Int) -> String {
        let sec = max(0, ms / 1000)
        return "\(sec / 60):\(String(format: "%02d", sec % 60))"
    }

    // MARK: - …メニュー

    private var trackMenu: some View {
        Menu {
            Button {
                Task { await spotify.toggleLike() }
            } label: {
                Label(spotify.isLiked == true ? "いいね解除" : "いいね",
                      systemImage: spotify.isLiked == true ? "heart.slash" : "heart")
            }
            if let albumID = spotify.track?.albumID {
                Button {
                    Task {
                        if let item = await spotify.fetchAlbumItem(id: albumID) {
                            pullSource = nil
                            pulledKey = nil
                            detailJacketHidden = false
                            selectedItem = item
                            go(to: .detail)
                        }
                    }
                } label: {
                    Label("アルバムに移動", systemImage: "opticaldisc")
                }
            }
            Button {
                queueReturn = .player
                go(to: .queue)
            } label: {
                Label("キュー", systemImage: "list.bullet")
            }
            if let track = spotify.track, let url = URL(string: "https://open.spotify.com/track/\(track.id)") {
                ShareLink(item: url) {
                    Label("共有", systemImage: "square.and.arrow.up")
                }
                Button {
                    if let appURL = URL(string: "spotify:track:\(track.id)") {
                        UIApplication.shared.open(appURL)
                    }
                } label: {
                    Label("Spotifyで開く", systemImage: "arrow.up.forward.app")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        }
    }

    // MARK: - 操作

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                Task { await spotify.setShuffle(!spotify.shuffleOn) }
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(spotify.shuffleOn ? .black : .white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .background(spotify.shuffleOn ? Color.white : Color.clear, in: Circle())
            }
            Spacer(minLength: 0)
            Button {
                Task { await spotify.previous() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 60)
            }
            Button(action: togglePlayPause) {
                Image(systemName: spotify.track?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.black)
                    .frame(width: 64, height: 64)
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            }
            .padding(.horizontal, 6)
            Button {
                Task { await spotify.next() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 60)
            }
            Spacer(minLength: 0)
            Button {
                Task { await spotify.cycleRepeat() }
            } label: {
                Image(systemName: spotify.repeatMode == "track" ? "repeat.1" : "repeat")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(spotify.repeatMode == "off" ? .white.opacity(0.85) : .black)
                    .frame(width: 40, height: 40)
                    .background(spotify.repeatMode == "off" ? Color.clear : Color.white, in: Circle())
            }
            Button {
                queueReturn = .player
                go(to: .queue)
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
            }
        }
        .buttonStyle(PressableStyle())
        .animation(Motion.small, value: spotify.shuffleOn)
        .animation(Motion.small, value: spotify.repeatMode)
        .animation(Motion.small, value: spotify.track?.isPlaying)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
        .padding(.top, 10)
    }

    // MARK: - 棚から抜き出す / 収める

    /// 抜き出し開始の形。常に正方形で、棚では回転で寝て背表紙だけ見える。
    private func pullStartFrame(source: CGRect, isShelf: Bool) -> CGRect {
        guard isShelf else { return source }
        let side = source.width * 0.90
        return CGRect(x: source.midX - side / 2, y: source.midY - side / 2,
                      width: side, height: side)
    }

    /// 開始時の寝具合。棚ではほぼ真横、グリッドではわずかな傾き。
    private func pullStartTilt(isShelf: Bool) -> (x: Double, y: Double) {
        isShelf ? (-82, 0) : (-14, 10)
    }

    /// 手前に浮き出した中間の形。少し大きく、少し上へ。
    private func pullLiftedFrame(source: CGRect, isShelf: Bool) -> CGRect {
        let side = isShelf ? min(source.width * 0.72, 220) : source.width * 1.3
        return CGRect(x: source.midX - side / 2,
                      y: source.midY - side / 2 - 16,
                      width: side, height: side)
    }

    /// 中間姿勢。棚では表紙の向きが90°（横向き）から0°へ回る途中（38°）で、
    /// 背表紙は左辺に付いたまま回っている。
    /// グリッドでは従来の斜め姿勢（平面内の傾き-15°）。
    private func pullDiagonalTilt(isShelf: Bool) -> (x: Double, y: Double, z: Double) {
        isShelf ? (-60, -22, 38) : (-48, -22, -15)
    }

    /// 開始時の表紙の向き。棚では下端が左にある横向き（90°）。
    private func pullStartRotation(isShelf: Bool) -> Double {
        isShelf ? 90 : 0
    }

    private func pullOut(item: LibraryItem, sourceFrame: CGRect, isShelf: Bool) {
        guard pull == nil, sourceFrame != .zero else {
            // フレームが取れない場合は通常遷移に落とす
            if pull == nil {
                selectedItem = item
                go(to: .detail)
            }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        pullGeneration += 1
        let generation = pullGeneration
        pullSource = (item, sourceFrame, isShelf)
        selectedItem = item
        detailJacketHidden = true
        let startTilt = pullStartTilt(isShelf: isShelf)
        pull = PullFlight(item: item,
                          frame: pullStartFrame(source: sourceFrame, isShelf: isShelf),
                          cornerRadius: 2, shadowRadius: 8,
                          rotation: pullStartRotation(isShelf: isShelf),
                          tiltX: startTilt.x, tiltY: startTilt.y, isShelf: isShelf)
        // 参照動画の形: 周囲と文字は素早く消え、主役だけが残る。
        // 斜めに傾いた板として浮き上がり、回転しながら正面を向いて収まる。
        // 第1窓（0〜0.30秒）: 周囲がフェードアウトし、主役は斜め姿勢へ
        let diagonal = pullDiagonalTilt(isShelf: isShelf)
        withAnimation(.easeOut(duration: 0.30)) {
            pulledKey = item.pullKey
            pullFadeOthers = true
            pullDim = 0.55
            pull?.frame = pullLiftedFrame(source: sourceFrame, isShelf: isShelf)
            pull?.cornerRadius = 6
            pull?.shadowRadius = 38
            pull?.rotation = diagonal.z
            pull?.tiltX = diagonal.x
            pull?.tiltY = diagonal.y
        }
        Task { @MainActor in
            // 第2窓（0.20秒〜）: 回転を正面まで続けながら詳細位置へ収まる。
            // 減衰を弱め、Z回転がわずかに行き過ぎてから戻る（動画の着地）
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard generation == pullGeneration, pull != nil else { return }
            var target = detailJacketBox.frame
            if target == .zero {
                target = pullLiftedFrame(source: sourceFrame, isShelf: isShelf)
            }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) {
                pull?.frame = target
                pull?.rotation = 0
                pull?.tiltX = 0
                pull?.tiltY = 0
                pull?.shadowRadius = 26
                pullDim = 0
                screen = .detail
            }
            try? await Task.sleep(nanoseconds: 620_000_000)
            guard generation == pullGeneration else { return }
            // 同じ位置・同じ大きさで詳細側のジャケットに受け渡す
            detailJacketHidden = false
            pull = nil
        }
    }

    private func returnToShelf() {
        guard pull == nil else { return }
        guard let source = pullSource,
              let selectedItem, selectedItem.pullKey == source.item.pullKey,
              detailJacketBox.frame != .zero else {
            pulledKey = nil
            pullFadeOthers = false
            detailJacketHidden = false
            go(to: .library)
            return
        }
        pullGeneration += 1
        let generation = pullGeneration
        detailJacketHidden = true
        pull = PullFlight(item: source.item,
                          frame: detailJacketBox.frame,
                          cornerRadius: 6, shadowRadius: 26, rotation: 0,
                          tiltX: 0, tiltY: 0, isShelf: source.isShelf)
        // 戻りは入りより速い逆再生。まず斜め姿勢へ浮き上がり、背景を落とす
        let diagonal = pullDiagonalTilt(isShelf: source.isShelf)
        withAnimation(.easeOut(duration: 0.18)) {
            pull?.frame = pullLiftedFrame(source: source.frame, isShelf: source.isShelf)
            pull?.shadowRadius = 38
            pull?.rotation = diagonal.z
            pull?.tiltX = diagonal.x
            pull?.tiltY = diagonal.y
            pullDim = 0.55
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard generation == pullGeneration, pull != nil else { return }
            let startTilt = pullStartTilt(isShelf: source.isShelf)
            // 棚の位置・向きへ収まりながら、周囲がフェードインする
            withAnimation(.spring(response: 0.38, dampingFraction: 0.90)) {
                pull?.frame = pullStartFrame(source: source.frame, isShelf: source.isShelf)
                pull?.cornerRadius = 2
                pull?.shadowRadius = 8
                pull?.rotation = pullStartRotation(isShelf: source.isShelf)
                pull?.tiltX = startTilt.x
                pull?.tiltY = startTilt.y
                pullDim = 0
                screen = .library
                pullFadeOthers = false
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard generation == pullGeneration else { return }
            pull = nil
            pulledKey = nil
            detailJacketHidden = false
        }
    }

    private func togglePlayPause() {
        guard spotify.isConnected else {
            showSettings = true
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            if spotify.track?.isPlaying == true {
                await spotify.pause()
            } else {
                await spotify.play()
            }
        }
    }

    /// 針を盤に載せたら再生する
    private func dropNeedle() {
        guard spotify.isConnected, spotify.track?.isPlaying != true else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await spotify.play() }
    }

    /// 針を盤から離したら一時停止する
    private func liftNeedle() {
        guard spotify.isConnected, spotify.track?.isPlaying == true else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await spotify.pause() }
    }

    /// 盤を1回転させると15秒分シークする
    private func scrubSeek(totalDegrees: Double) {
        guard let track = spotify.track, track.durationMs > 0 else { return }
        let deltaMs = Int(totalDegrees / 360 * 15_000)
        let current = track.interpolatedProgressMs(now: Date())
        let target = min(track.durationMs - 500, max(0, current + deltaMs))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await spotify.seek(positionMs: target) }
    }
}

// MARK: - 設定

private struct SettingsView: View {
    @ObservedObject var spotify: SpotifyClient
    @Binding var discStyleRaw: String
    @Binding var spinSpeed: Double
    @Binding var showLyrics: Bool
    @Binding var showJacket: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Spotify") {
                    TextField("Client ID", text: $spotify.clientID)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if spotify.isConnected {
                        Button("接続を解除", role: .destructive) { spotify.disconnect() }
                    } else {
                        Button("Spotifyに接続") { spotify.connect() }
                    }
                    Text(spotify.status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("MusicRainと同じClient IDがそのまま使えます。Redirect URIもMusicRain用の glassrain://callback を流用するので、Spotify側の登録変更は不要です。ライブラリ表示にはプレイリスト読み取り権限が追加されているため、v1から更新した場合は一度接続し直してください。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("盤") {
                    Picker("デザイン", selection: $discStyleRaw) {
                        ForEach(DiscStyle.allCases) { style in
                            Text(style.rawValue).tag(style.rawValue)
                        }
                    }
                    Picker("回転速度", selection: $spinSpeed) {
                        Text("ゆっくり").tag(60.0)
                        Text("33⅓ rpm").tag(200.0)
                        Text("45 rpm").tag(270.0)
                    }
                    Toggle("ジャケットを表示", isOn: $showJacket)
                }
                Section("表示") {
                    Toggle("歌詞（LRCLIB）", isOn: $showLyrics)
                }
                Section {
                    Text("盤をタップで再生/一時停止、盤を回すとスクラッチでシーク（1回転=15秒）、ジャケットをタップで前に出ます。「おまかせ」では曲ごとに模様（ブラック／グリッター／スプラッター／マーブル／ホワイトマーブル／カラー）が変わります。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
    }
}


/// 歌詞タップで開く全歌詞表示。現在行をハイライトして自動スクロールし、
/// 行タップでその位置へシークする。
private struct FullLyricsView: View {
    @ObservedObject var spotify: SpotifyClient
    @ObservedObject var lyrics: LyricsClient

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
                VStack(spacing: 3) {
                    Text(spotify.track?.title ?? "")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(spotify.track?.artist ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
                .padding(.top, 22)
                .padding(.bottom, 14)
                .padding(.horizontal, 24)

                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch lyrics.state {
        case .synced(let lines):
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let progress = spotify.track?.interpolatedProgressMs(now: context.date) ?? 0
                let current = lyrics.currentIndex(progressMs: progress)
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.title3.weight(index == current ? .bold : .medium))
                                    .foregroundStyle(.white.opacity(index == current ? 1 : 0.45))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        Task { await spotify.seek(positionMs: line.timeMs) }
                                    }
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 30)
                        .animation(Motion.small, value: current)
                    }
                    .onChange(of: current) { _, newValue in
                        if let newValue {
                            withAnimation(.spring(response: 0.5, dampingFraction: 1.0)) {
                                proxy.scrollTo(newValue, anchor: .center)
                            }
                        }
                    }
                    .onAppear {
                        if let current {
                            proxy.scrollTo(current, anchor: .center)
                        }
                    }
                }
            }
        case .plain(let text):
            ScrollView(showsIndicators: false) {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 30)
            }
        case .loading:
            Spacer()
            ProgressView().tint(.white)
            Spacer()
        case .instrumental:
            message("インストゥルメンタルです")
        default:
            message("歌詞が見つかりませんでした")
        }
    }

    private func message(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).foregroundStyle(.white.opacity(0.65))
            Spacer()
        }
    }
}
