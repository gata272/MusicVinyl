import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var spotify = SpotifyClient()
    @StateObject private var lyrics = LyricsClient()
    @StateObject private var engine = SpinEngine()

    @AppStorage("discStyle") private var discStyleRaw = DiscStyle.auto.rawValue
    @AppStorage("centerLabelStyle") private var centerLabelRaw = CenterLabelStyle.auto.rawValue
    @AppStorage("pictureCenterStyle") private var pictureCenterRaw = PictureCenterStyle.full.rawValue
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

    private func go(to next: Screen, anim override: Animation? = nil) {
        // 再生画面以外への移動では、予約済みの再生後遷移を取り消す
        if next != .player { playTransitionGeneration += 1 }
        // 抜き出し遷移を通らない画面移動では、棚の沈み込みを残さない
        if pull == nil {
            pulledKey = nil
            pullFadeOthers = false
            detailJacketHidden = false
            if next == .detail { detailReveal = 1 }
            if next != .detail { pullSource = nil }
        }
        let anim = override ?? (depth(next) > depth(screen) ? Motion.screenIn : Motion.screenOut)
        withAnimation(anim) { screen = next }
    }
    @State private var screen: Screen = .player
    /// 再生後遷移の予約世代。戻る操作で進めて予約を無効化する
    @State private var playTransitionGeneration = 0

    /// 詳細から再生が始まったら、一拍（0.82秒、盤が出きるまで）置いて再生画面へ移る。
    /// その間に戻る操作があれば取り消す。既に再生画面なら何もしない
    private func schedulePlayerTransition() {
        guard screen == .detail, pull == nil else { return }
        playTransitionGeneration += 1
        let generation = playTransitionGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 820_000_000)
            guard generation == playTransitionGeneration,
                  screen == .detail, pull == nil else { return }
            // 詳細が少し沈み、再生画面のレコードが減速して収まる
            go(to: .player, anim: .spring(response: 0.5, dampingFraction: 0.92))
        }
    }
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
        var tiltX: Double // X軸回転。棚では寝た状態から正面(0°)へ回る（下半分は符号反転）
        var tiltY: Double // Y軸回転。横向き棚では寝た状態から正面へ回る軸
        var isShelf: Bool
        var horizontal: Bool // 横向き棚から抜き出されたか
        // 背表紙は表紙と1つの容器に入れて単一の3D変換で回す剛体。
        // 付いている辺（棚の上半分は左辺、下半分は右辺）と、
        // 表紙の辺に対する厚みの比だけを持ち、位置・角度は補間しない
        var spineSide: CGFloat // -1=左辺 +1=右辺
        var spineDepthRatio: CGFloat
        // 背表紙の背景は棚・飛行中・戻りの全段階で同一描画
        // （ぼかしジャケット＋黒0.45）。切り替え・クロスフェードはしない。
        // 画像の大きさは棚の帯と同じ倍率（棚の帯幅1.13×表紙÷ShelfTiltのscale）
        var spineBackgroundScale: CGFloat
        var spineOpacity: Double
        var subtitleOpacity: Double
        var perspective: Double // 棚の姿勢では棚と同じ0.20、飛行中は0.35
        var opacity: Double // ShelfTiltの不透明度（中央から離れるほど薄い）
        var shadowOpacity: Double
        var shadowY: CGFloat
        var shelfShade: Double // 棚の陰影グラデーションの強さ（棚=1、飛行・詳細=0）
        var strokeOpacity: Double // 輪郭線。棚・詳細には無いので両端0、飛行中だけ出す
        var gloss: Double // 飛行・詳細の光沢と面の暗さの強さ（棚・グリッド=0、飛行・詳細=1）
    }
    @State private var pull: PullFlight?
    @State private var pullDim: Double = 0
    @State private var pulledKey: String?
    /// 周囲を消すかどうか。画面端のアルバムを戻す際に前後が跳ぶ
    /// 部分だけに限定する（開く時と通常の戻りでは周囲を表示したまま）
    @State private var pullFadeOthers = false
    @State private var detailJacketHidden = false
    /// 詳細画面（背景・文字）の表示度。ジャケット到着に合わせて上げる
    @State private var detailReveal: Double = 0
    @State private var pullGeneration = 0
    /// 戻る時に収まる元の位置
    @State private var pullSource: (item: LibraryItem, frame: CGRect, isShelf: Bool, t: Double, horizontal: Bool)?
    /// 画面サイズ。中間姿勢が画面端からはみ出さないよう止めるのに使う
    @State private var screenSize: CGSize = .zero
    @State private var detailJacketBox = FrameBox()

    private var discStyle: DiscStyle { DiscStyle(rawValue: discStyleRaw) ?? .auto }
    private var centerLabelStyle: CenterLabelStyle { CenterLabelStyle(rawValue: centerLabelRaw) ?? .auto }
    private var pictureCenterStyle: PictureCenterStyle { PictureCenterStyle(rawValue: pictureCenterRaw) ?? .full }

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

                LibraryView(spotify: spotify, onSelect: { item, frame, isShelf, t, horizontal in
                    pullOut(item: item, sourceFrame: frame, isShelf: isShelf, t: t,
                            horizontal: horizontal)
                }, onOpenSettings: { showSettings = true },
                   onBack: { go(to: .player) },
                   pulledKey: pulledKey, fadeOthers: pullFadeOthers)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .opacity(screen == .library || pull != nil ? 1 : 0)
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
                    }, onPlayStarted: {
                        schedulePlayerTransition()
                    }, hideJacket: detailJacketHidden, jacketBox: detailJacketBox)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(screen == .detail ? detailReveal : 0)
                    // 抜き出し中は変形を止め、ジャケット位置を実測どおりに保つ
                    .scaleEffect(screen == .detail || pull != nil ? 1 : 0.96)
                    .offset(y: screen == .detail || pull != nil ? 0 : 18)
                    .allowsHitTesting(screen == .detail && pull == nil)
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
                    miniPlayer
                        .padding(.horizontal, 18)
                        .padding(.bottom, 14)
                        .frame(width: geo.size.width, height: geo.size.height,
                               alignment: .bottom)
                        .allowsHitTesting(pull == nil)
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
                // 背表紙は表紙の横の端（上半分は左辺、下半分は右辺）に
                // 付いている。その位置関係を剛体として固定し、表紙の下端が
                // 左側にある横向きの状態から回転して、上下が画面と合う
                // 向きに収まる。
                if let pull {
                    let origin = geo.frame(in: .global).origin
                    let side = pull.frame.width
                    // 棚の下半分（背表紙が右辺）だけ陰影の向きを反転する
                    let shadeFlipped = pull.isShelf && pull.spineSide > 0
                    // 表紙と背表紙は単一の回転行列で回る剛体として描く。
                    // 背表紙は表紙の辺（上半分は左辺、下半分は右辺）に
                    // 直角に付いた面で、位置・角度を別々に補間しない。
                    ZStack {
                        // ジャケット面。棚では絵柄自体が横向き（下端が左）から
                        // 回転して上下が合う。背表紙との関係は変わらない。
                        AsyncImage(url: pull.item.imageURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                ZStack {
                                    Color.clear
                                    Image(systemName: "opticaldisc")
                                        .foregroundStyle(.white.opacity(0.4))
                                }
                            }
                        }
                        .frame(width: side, height: side)
                        .clipped()
                        // 寝ている間は面が暗く、正面を向くにつれて明るくなる
                        .overlay(Color.black.opacity(0.22 * pull.gloss
                            * abs(sin((pull.horizontal ? pull.tiltY : pull.tiltX) * .pi / 180))))
                        // 陰影・光沢は表紙の回転の内側に掛け、表紙の形で
                        // 切り取る。回転の外側に掛けると、陰影の正方形だけが
                        // 表紙と違う回転で残り、回転途中で表紙からはみ出す
                        // 半透明の板として見える（実機動画で確認）。
                        // 開始姿勢（回転90°）で棚の陰影と方向が一致するよう、
                        // グラデーションの向きは回転90°ぶん逆に取ってある:
                        // 棚の上→下はローカルの左→右、棚の下→上（下半分の
                        // 反転）はローカルの右→左。強さは姿勢パラメータで
                        // 連続補間し、両端では棚・詳細と一致する
                        .overlay(
                            LinearGradient(colors: [.white.opacity(0.18), .clear, .black.opacity(0.40)],
                                           startPoint: shadeFlipped ? .trailing : .leading,
                                           endPoint: shadeFlipped ? .leading : .trailing)
                                .opacity(pull.shelfShade)
                        )
                        .overlay(
                            // 横向き棚では絵柄が正立しているので、棚の描画
                            // （背表紙側の上角→反対側の下角）と方向を合わせる
                            LinearGradient(colors: [.clear, .white.opacity(0.14), .clear],
                                           startPoint: pull.horizontal
                                               ? (shadeFlipped ? .topTrailing : .topLeading)
                                               : (shadeFlipped ? .bottomTrailing : .bottomLeading),
                                           endPoint: pull.horizontal
                                               ? (shadeFlipped ? .bottomLeading : .bottomTrailing)
                                               : (shadeFlipped ? .topLeading : .topTrailing))
                                .opacity(pull.shelfShade)
                        )
                        .overlay(
                            LinearGradient(colors: [.white.opacity(0.20), .clear, .clear],
                                           startPoint: .topLeading, endPoint: .center)
                                .opacity(pull.gloss)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: pull.cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: pull.cornerRadius, style: .continuous)
                                .strokeBorder(.white.opacity(pull.strokeOpacity), lineWidth: 0.5)
                        )
                        // 表紙への剛体変換。背表紙の四角形も同じ角度から
                        // 同じ回転行列で計算される
                        .rotationEffect(.degrees(pull.rotation))
                        // 傾きはX・Yを合成した単一の3D回転で掛ける。
                        // rotation3DEffectを2段重ねると透視が2回掛かり、
                        // 背表紙（単一の回転行列で投影）と回転途中でずれる
                        .modifier(CoverTiltModifier(tiltX: pull.tiltX, tiltY: pull.tiltY,
                                                    perspective: pull.perspective))
                        // 影は棚・詳細と同じく表紙だけに掛ける
                        // （容器に掛けると背表紙まで影を落として両端で跳ぶ）
                        .shadow(color: .black.opacity(pull.shadowOpacity),
                                radius: pull.shadowRadius, y: pull.shadowY)

                        // 背表紙（表紙の辺に直角に付いた厚みの面）。
                        // SwiftUIの入れ子3D変換は平面化されて直角の面が
                        // 消えてしまうため、背表紙は表紙と同じ回転行列
                        // （向き・傾きX・傾きY）から四角形を計算して描く。
                        // 位置・角度を別々に補間しないので、表紙と完全に
                        // 同じ回転をし、蝶番の辺は常に一致する。
                        // 背表紙の背景は全段階で棚と同じ描画（ぼかし
                        // ジャケット＋黒0.45）。以前は飛行中に灰色
                        // グラデーションへクロスフェードしており、背景が
                        // 急に切り替わって見えた。画像の倍率も棚の帯と
                        // 同じにし、帯の中心に画像中心を合わせる
                        // （SpineQuadModifier側で帯中心へ寄せる）ので、
                        // 開始・収まりで棚の帯と絵柄まで一致する
                        ZStack {
                            Color.black
                            AsyncImage(url: pull.item.imageURL) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().scaledToFill()
                                }
                            }
                            .frame(width: side * pull.spineBackgroundScale,
                                   height: side * pull.spineBackgroundScale)
                            .clipped()
                            .blur(radius: 3)
                            .saturation(1.25)
                            .overlay(Color.black.opacity(0.45))
                        }
                        .frame(width: side * 1.6, height: side * 1.6)
                        .modifier(SpineQuadModifier(
                            rotation: pull.rotation, tiltX: pull.tiltX,
                            tiltY: pull.tiltY, side: side,
                            spineSide: pull.spineSide,
                            depthRatio: pull.spineDepthRatio,
                            perspective: pull.perspective,
                            title: pull.item.name, subtitle: pull.item.subtitle,
                            subtitleOpacity: pull.subtitleOpacity))
                        .opacity(pull.spineOpacity)
                    }
                    .frame(width: side, height: side)
                    .opacity(pull.opacity)
                    .position(x: pull.frame.midX - origin.x,
                              y: pull.frame.midY - origin.y)
                    .allowsHitTesting(false)
                    .zIndex(10)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .onChange(of: geo.size) { _, newSize in screenSize = newSize }
            .onAppear { screenSize = geo.size }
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
            Task {
                // Spotifyを起こして戻り、再生が始まった場合も一拍置いて移る
                if await spotify.retryPendingPlay() {
                    schedulePlayerTransition()
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(
                spotify: spotify,
                discStyleRaw: $discStyleRaw,
                centerLabelRaw: $centerLabelRaw,
                pictureCenterRaw: $pictureCenterRaw,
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
                        HStack(spacing: 5) {
                            if spotify.track?.isPlaying == true {
                                Image(systemName: "waveform")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(MVTheme.accent)
                                    .symbolEffect(.variableColor.iterative, isActive: true)
                            }
                            Text(spotify.track?.title ?? "再生中の曲がありません")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                                .lineLimit(1)
                        }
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
            .accessibilityLabel(spotify.track.map { "\($0.title)、\($0.artist)" } ?? "再生中の曲がありません")
            .accessibilityHint("再生画面を開く")

            Button(action: togglePlayPause) {
                Image(systemName: spotify.track?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(spotify.track?.isPlaying == true ? "一時停止" : "再生")
            // 次の曲へは再生画面に戻らず1タップで
            Button {
                Task { await spotify.next() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 40, height: 44)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("次の曲")
            Button {
                queueReturn = screen
                go(to: .queue)
            } label: {
                Image(systemName: "list.bullet")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 40, height: 44)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("キュー")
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
                if geo.size.width > geo.size.height {
                    landscapePlayer(geo: geo)
                } else {
                    portraitPlayer(geo: geo)
                }
            }
        }
    }

    /// 縦向き: 上に盤、下に曲情報と操作
    private func portraitPlayer(geo: GeometryProxy) -> some View {
        // GeometryReaderが画面より大きい幅を返す環境でも
        // 見切れないよう、レイアウト幅に上限を付けて各行の幅を固定する。
        let layoutWidth = geo.size.width >= 700
            ? min(geo.size.width, 640)
            : geo.size.width
        let rowWidth = layoutWidth - 44
        let compact = geo.size.height < 520
        let infoHeight: CGFloat = compact ? (spotify.track == nil ? 124 : 92) : 150
        let reserved: CGFloat = 48 + infoHeight + 54 + 112 + 20
        let side = max(170, min(layoutWidth - 40, geo.size.height - reserved))
        return VStack(spacing: 0) {
            topBar
                .frame(width: rowWidth)
                .layoutPriority(1)
            turntable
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

    /// 横向き: 左に盤を大きく、右に操作パネル。
    /// 縦レイアウトを横に伸ばすと盤が小さく操作バーが見切れるため分ける
    private func landscapePlayer(geo: GeometryProxy) -> some View {
        // 右パネルは操作ボタン列が収まる幅を確保し、残りを盤に回す
        let panelWidth = max(340, min(460, geo.size.width * 0.46))
        let side = max(200, min(geo.size.height - 16,
                                geo.size.width - panelWidth - 54))
        return HStack(alignment: .center, spacing: 18) {
            turntable
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity)
            VStack(spacing: 0) {
                topBar
                trackInfo(compact: true, landscape: true)
                // 空白にせず、残り高さいっぱいに歌詞を出す
                // （過ぎた行も含め、画面サイズで表示量が変わる）
                if showLyrics, let track = spotify.track {
                    lyricWindow(track: track)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { showFullLyrics = true }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("全歌詞を開く")
                } else {
                    Spacer(minLength: 6)
                }
                progressBar
                    .padding(.top, 10)
                controls
                    .padding(.bottom, 10)
            }
            .frame(width: panelWidth)
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 18)
        .frame(width: geo.size.width, height: geo.size.height)
    }

    private var turntable: some View {
        TurntableView(
            engine: engine,
            artwork: spotify.artwork,
            artworkAverage: spotify.artworkAverage,
            discStyle: discStyle,
            centerLabelStyle: centerLabelStyle,
            pictureCenterStyle: pictureCenterStyle,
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
        // 盤・ジャケットのタップは操作ボタンと重複するため、VoiceOverでは操作部品に集約する
        .accessibilityHidden(true)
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
        AmbientBackground(artwork: spotify.artwork, dim: 0.42)
            .animation(Motion.ambient, value: spotify.track?.id)
    }

    // MARK: - 上部バー

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                go(to: .library)
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.body.weight(.medium))
                    .glassCircle()
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("ライブラリ")
            VStack(alignment: .leading, spacing: 1) {
                Text("MusicVinyl")
                    .font(.headline)
                    .tracking(0.4)
                    .foregroundStyle(.white)
                HStack(spacing: 4) {
                    Circle()
                        .fill(spotify.isConnected ? MVTheme.accent : .white.opacity(0.35))
                        .frame(width: 5, height: 5)
                    Text(spotify.status)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer()
            if showJacket {
                Button {
                    jacketFront.toggle()
                } label: {
                    Image(systemName: jacketFront ? "opticaldisc" : "square.stack")
                        .font(.body.weight(.medium))
                        .contentTransition(.symbolEffect(.replace))
                        .glassCircle(foreground: .white.opacity(0.92))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(jacketFront ? "盤を前に出す" : "ジャケットを前に出す")
            }
            trackMenu
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.body.weight(.medium))
                    .glassCircle(foreground: .white.opacity(0.92))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("設定")
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    // MARK: - 曲情報と歌詞

    private func trackInfo(compact: Bool, landscape: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let track = spotify.track {
                HStack(alignment: .center, spacing: 8) {
                    Text(track.title)
                        .font(landscape ? .title2.weight(.bold) : .title.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // いいねは…メニューを開かず1タップで
                    Button {
                        Task { await spotify.toggleLike() }
                    } label: {
                        Image(systemName: spotify.isLiked == true ? "heart.fill" : "heart")
                            .font(.title3.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(spotify.isLiked == true
                                             ? MVTheme.accent : .white.opacity(0.75))
                            .frame(width: MVTheme.tapSize, height: MVTheme.tapSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(spotify.isLiked == true ? "いいね解除" : "いいね")
                    .accessibilityValue(spotify.isLiked == true ? "いいね済み" : "")
                    .animation(Motion.small, value: spotify.isLiked)
                }
                // アーティスト—アルバム行タップでアルバム詳細へ（1タップ）
                Button {
                    openCurrentAlbum()
                } label: {
                    HStack(spacing: 5) {
                        Text(track.artist + (track.albumName.isEmpty ? "" : " — \(track.albumName)"))
                            .font(.subheadline)
                            .lineLimit(1)
                        if track.albumID != nil {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .opacity(0.6)
                        }
                    }
                    .foregroundStyle(.white.opacity(0.65))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.99))
                .accessibilityHint(track.albumID != nil ? "アルバム詳細を開く" : "")
                // 横向きはパネル下のlyricWindowが受け持つ
                if showLyrics && !compact && !landscape {
                    lyricLine(track: track)
                        .contentShape(Rectangle())
                        .onTapGesture { showFullLyrics = true }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("全歌詞を開く")
                }
                if !compact, !landscape, let next = spotify.nextTrackTitle {
                    HStack(spacing: 4) {
                        Image(systemName: "forward.end")
                            .font(.caption2.weight(.semibold))
                        Text(next)
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.top, 2)
                }
            } else if spotify.isConnected {
                Text("再生中の曲がありません")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Spotifyで再生を始めると、針が落ちて盤が回ります")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                Button {
                    go(to: .library)
                } label: {
                    Label("ライブラリから選ぶ", systemImage: "square.grid.2x2")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .frame(minHeight: MVTheme.tapSize)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .padding(.top, 8)
            } else {
                Text("Spotify未接続")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("MusicRainと同じClient IDで接続できます")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                // 設定を開かずここから直接接続（Client ID未入力なら設定へ）
                Button {
                    if spotify.clientID.trimmingCharacters(in: .whitespaces).isEmpty {
                        showSettings = true
                    } else {
                        spotify.connect()
                    }
                } label: {
                    Label("Spotifyに接続", systemImage: "link")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .frame(minHeight: MVTheme.tapSize)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, landscape ? 4 : 14)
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
                    HStack(alignment: .top, spacing: 10) {
                        Capsule()
                            .fill(MVTheme.accent)
                            .frame(width: 3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(lines[index].text.isEmpty ? "♪" : lines[index].text)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.97))
                                .lineLimit(1)
                            if index + 1 < lines.count {
                                Text(lines[index + 1].text)
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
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

    /// 横向きパネル用: 残り高さに収まる分だけ歌詞を出す。
    /// 過ぎた行は薄く、現在行を上から1/3あたりに置いて先も見せる。
    /// iPhone横は数行、iPad横は十数行と画面サイズで表示量が変わる。
    private func lyricWindow(track: TrackInfo) -> some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 0.4)) { context in
                let progress = track.interpolatedProgressMs(now: context.date)
                let rowHeight: CGFloat = 34
                let visible = max(2, Int(geo.size.height / rowHeight))
                Group {
                    if lyrics.trackID == track.id,
                       case .synced(let lines) = lyrics.state, !lines.isEmpty {
                        let current = lyrics.currentIndex(progressMs: progress) ?? 0
                        // 現在行が上から1/3に来るよう窓を切り取る
                        let start = min(max(0, current - visible / 3),
                                        max(0, lines.count - visible))
                        let end = min(lines.count, start + visible)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(start..<end, id: \.self) { index in
                                HStack(alignment: .center, spacing: 10) {
                                    Capsule()
                                        .fill(index == current
                                              ? MVTheme.accent : .clear)
                                        .frame(width: 3, height: 20)
                                    Text(lines[index].text.isEmpty
                                         ? "♪" : lines[index].text)
                                        .font(.body.weight(
                                            index == current ? .semibold : .regular))
                                        .foregroundStyle(.white.opacity(
                                            index == current ? 0.97
                                                : index < current ? 0.32 : 0.55))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .frame(height: rowHeight)
                            }
                            Spacer(minLength: 0)
                        }
                        .animation(Motion.small, value: current)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height,
                       alignment: .topLeading)
            }
        }
        .padding(.top, 8)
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
                            .frame(width: seekDragFraction == nil ? 13 : 19,
                                   height: seekDragFraction == nil ? 13 : 19)
                            .offset(x: geo.size.width * fraction
                                    - (seekDragFraction == nil ? 6.5 : 9.5))
                            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                            .animation(Motion.small, value: seekDragFraction == nil)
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
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("再生位置")
                .accessibilityValue("\(timeText(ms: Int(fraction * Double(duration)))) / \(timeText(ms: duration))")
                .accessibilityAdjustableAction { direction in
                    guard duration > 0 else { return }
                    let delta = direction == .increment ? 10_000 : -10_000
                    let target = min(max(progress + delta, 0), duration)
                    Task { await spotify.seek(positionMs: target) }
                }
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
            if spotify.track?.albumID != nil {
                Button {
                    openCurrentAlbum()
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
                .font(.body.weight(.semibold))
                .glassCircle(foreground: .white.opacity(0.92))
        }
        .accessibilityLabel("曲のメニュー")
    }

    /// 再生中アルバムの詳細へ。曲情報行と…メニューの共通導線
    private func openCurrentAlbum() {
        guard let albumID = spotify.track?.albumID else { return }
        Task {
            if let item = await spotify.fetchAlbumItem(id: albumID) {
                pullSource = nil
                pulledKey = nil
                detailJacketHidden = false
                selectedItem = item
                go(to: .detail)
            }
        }
    }

    // MARK: - 操作

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                Task { await spotify.setShuffle(!spotify.shuffleOn) }
            } label: {
                Image(systemName: "shuffle")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(spotify.shuffleOn ? .black : .white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(spotify.shuffleOn ? Color.white : Color.clear, in: Circle())
            }
            .accessibilityLabel("シャッフル")
            .accessibilityValue(spotify.shuffleOn ? "オン" : "オフ")
            Spacer(minLength: 0)
            Button {
                Task { await spotify.previous() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 60)
            }
            .accessibilityLabel("前の曲")
            Button(action: togglePlayPause) {
                Image(systemName: spotify.track?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.largeTitle.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.black)
                    .frame(width: 68, height: 68)
                    .background(
                        LinearGradient(colors: [.white, Color(white: 0.88)],
                                       startPoint: .top, endPoint: .bottom),
                        in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                    .shadow(color: .black.opacity(0.40), radius: 12, y: 5)
            }
            .accessibilityLabel(spotify.track?.isPlaying == true ? "一時停止" : "再生")
            .padding(.horizontal, 6)
            Button {
                Task { await spotify.next() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 60)
            }
            .accessibilityLabel("次の曲")
            Spacer(minLength: 0)
            Button {
                Task { await spotify.cycleRepeat() }
            } label: {
                Image(systemName: spotify.repeatMode == "track" ? "repeat.1" : "repeat")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(spotify.repeatMode == "off" ? .white.opacity(0.85) : .black)
                    .frame(width: 44, height: 44)
                    .background(spotify.repeatMode == "off" ? Color.clear : Color.white, in: Circle())
            }
            .accessibilityLabel("リピート")
            .accessibilityValue(spotify.repeatMode == "track" ? "1曲リピート" : spotify.repeatMode == "off" ? "オフ" : "全曲リピート")
            Button {
                queueReturn = .player
                go(to: .queue)
            } label: {
                Image(systemName: "list.bullet")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("キュー")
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

    /// 飛行ジャケットの姿勢一式。開始・中間・到着で同じ項目を補間する。
    struct PullPose {
        var frame: CGRect
        var cornerRadius: CGFloat
        var shadowRadius: CGFloat
        var rotation: Double
        var tiltX: Double
        var tiltY: Double
        var spineOpacity: Double
        var subtitleOpacity: Double
        var perspective: Double
        var opacity: Double
        var shadowOpacity: Double
        var shadowY: CGFloat
        var shelfShade: Double
        var gloss: Double
        var strokeOpacity: Double
    }

    private func makeFlight(item: LibraryItem, pose: PullPose, isShelf: Bool,
                            horizontal: Bool = false,
                            spineSide: CGFloat, spineDepthRatio: CGFloat,
                            spineBackgroundScale: CGFloat) -> PullFlight {
        PullFlight(item: item, frame: pose.frame, cornerRadius: pose.cornerRadius,
                   shadowRadius: pose.shadowRadius, rotation: pose.rotation,
                   tiltX: pose.tiltX, tiltY: pose.tiltY, isShelf: isShelf,
                   horizontal: horizontal,
                   spineSide: spineSide, spineDepthRatio: spineDepthRatio,
                   spineBackgroundScale: spineBackgroundScale,
                   spineOpacity: pose.spineOpacity,
                   subtitleOpacity: pose.subtitleOpacity,
                   perspective: pose.perspective, opacity: pose.opacity,
                   shadowOpacity: pose.shadowOpacity, shadowY: pose.shadowY,
                   shelfShade: pose.shelfShade, strokeOpacity: pose.strokeOpacity, gloss: pose.gloss)
    }

    /// 背表紙が付いている辺と厚み比。棚の上半分は左辺、下半分は右辺
    /// （中央で表紙が裏返る棚の描画に合わせる）。厚みは、開始姿勢で
    /// 投影される帯の幅が棚の帯の高さ（16×ShelfTiltのscale）と
    /// 一致するよう幾何から解く。補正係数で合わせると t によって
    /// 帯幅が最大約1.5ptずれ、回転中のズレとして見える。
    private func spineGeometry(source: CGRect, isShelf: Bool, t: Double,
                               horizontal: Bool = false)
        -> (side: CGFloat, depthRatio: CGFloat, backgroundScale: CGFloat) {
        if isShelf {
            let scale = 1 - abs(t) * 0.04
            // 横向き棚では項目の高さが表紙の大きさを決める
            let side = (horizontal ? source.height : source.width) * 0.90 * scale
            let tiltX = t >= 0 ? 90 - t * 27 : -90 - t * 27
            let spineSide: CGFloat = t >= 0 ? 1 : -1
            // 帯幅は厚みに対して単調なので二分法で解く
            var lo = 0.0, hi = 64.0
            for _ in 0..<40 {
                let mid = (lo + hi) / 2
                let w = horizontal
                    ? SpineQuadModifier.bandWidth(
                        rotation: 0, tiltX: 0,
                        tiltY: t < 0 ? 90 + t * 27 : -90 + t * 27,
                        side: side, spineSide: spineSide, depth: mid,
                        perspective: 0.20)
                    : SpineQuadModifier.bandWidth(
                        rotation: 90, tiltX: tiltX, tiltY: 0, side: side,
                        spineSide: spineSide, depth: mid, perspective: 0.20)
                if w < 16 * scale { lo = mid } else { hi = mid }
            }
            // 背景画像の倍率は棚の帯（幅1.13×表紙、ShelfTiltのscale込み）と一致させる
            return (spineSide, CGFloat((lo + hi) / 2) / max(side, 1), CGFloat(1.13 / scale))
        }
        return (-1, 16 / max(source.width, 1), 1.13)
    }

    private func applyPose(_ pose: PullPose) {
        pull?.frame = pose.frame
        pull?.cornerRadius = pose.cornerRadius
        pull?.shadowRadius = pose.shadowRadius
        pull?.rotation = pose.rotation
        pull?.tiltX = pose.tiltX
        pull?.tiltY = pose.tiltY
        pull?.spineOpacity = pose.spineOpacity
        pull?.subtitleOpacity = pose.subtitleOpacity
        pull?.perspective = pose.perspective
        pull?.opacity = pose.opacity
        pull?.shadowOpacity = pose.shadowOpacity
        pull?.shadowY = pose.shadowY
        pull?.shelfShade = pose.shelfShade
        pull?.gloss = pose.gloss
        pull?.strokeOpacity = pose.strokeOpacity
    }

    /// 棚での実際の姿勢（LibraryView.shelfItem + ShelfTilt と同じ計算）。
    /// タップ位置（中心からの距離 t）で傾き・向き・背表紙位置が変わるため、
    /// 固定角度から始めると瞬間移動になる。開始姿勢はこれに一致させる。
    private func shelfPose(source: CGRect, t: Double, horizontal: Bool = false) -> PullPose {
        if horizontal {
            // 横向き棚の実姿勢（LibraryView.shelfItemHorizontal + ShelfTilt）。
            // 表紙は正立したままY軸で寝ており、左半分は左辺、右半分は
            // 右辺に背表紙が付く。傾きは左半分 90+27t、右半分 -90+27t で、
            // どちらも表側が見える経路なので絵柄は反転しない
            let scale = 1 - abs(t) * 0.04
            let side = source.height * 0.90 * scale
            let tiltDeg = abs(t) * 27
            let faceOffset: CGFloat = (t < 0 ? 1 : -1) * (8 + 9 * sin(tiltDeg * .pi / 180))
            let centerX = source.midX + (faceOffset - t * 10) * scale
            return PullPose(
                frame: CGRect(x: centerX - side / 2, y: source.midY - side / 2,
                              width: side, height: side),
                cornerRadius: 0, shadowRadius: 16 * scale,
                rotation: 0, tiltX: 0, tiltY: t < 0 ? 90 + t * 27 : -90 + t * 27,
                spineOpacity: 1, subtitleOpacity: 1,
                perspective: 0.20, opacity: 1 - abs(t) * 0.20,
                shadowOpacity: 0.6, shadowY: 12 * scale, shelfShade: 1, gloss: 0,
                strokeOpacity: 0)
        }
        let scale = 1 - abs(t) * 0.04 // ShelfTilt
        let faceSize = source.width * 0.90
        let side = faceSize * scale
        let tiltDeg = abs(t) * 27
        let faceOffset: CGFloat = (t < 0 ? 1 : -1) * (8 + 9 * sin(tiltDeg * .pi / 180))
        let centerY = source.midY + (faceOffset - t * 10) * scale // ShelfTiltのoffset→scale順
        // 傾きの符号は中央を境に反転させる。上半分は -90-27t、
        // 下半分は +90-27t。どちらも棚の投影（四隅の位置）は実姿勢と
        // 一致するが、下半分で -90-27t のまま回すと傾きが -90° を超えて
        // 表紙の裏面が見え、絵柄が鏡像に反転してしまう。符号を反転した
        // 経路では表側が連続して正面を向くので反転しない。
        let tiltX = t >= 0 ? 90 - t * 27 : -90 - t * 27
        return PullPose(
            frame: CGRect(x: source.midX - side / 2, y: centerY - side / 2,
                          width: side, height: side),
            cornerRadius: 0, shadowRadius: 16 * scale,
            rotation: 90, tiltX: tiltX, tiltY: 0,
            spineOpacity: 1, subtitleOpacity: 1,
            // 透視も棚（0.20）に一致させる。飛行中の0.35のままだと
            // 手前端が約7%長く・中心が最大約6pt外へ跳ぶ（数値監査済み）
            perspective: 0.20, opacity: 1 - abs(t) * 0.20,
            shadowOpacity: 0.6, shadowY: 12 * scale, shelfShade: 1, gloss: 0, strokeOpacity: 0)
    }

    /// グリッドでの実際の姿勢（セルそのまま、背表紙はまだ無い）
    private func gridPose(source: CGRect) -> PullPose {
        PullPose(frame: source, cornerRadius: 2, shadowRadius: 0,
                 rotation: 0, tiltX: 0, tiltY: 0,
                 spineOpacity: 0, subtitleOpacity: 0,
                 perspective: 0.35, opacity: 1,
                 shadowOpacity: 0, shadowY: 0, shelfShade: 0, gloss: 0, strokeOpacity: 0)
    }

    /// 手前に浮き出した斜めの中間姿勢
    private func diagonalPose(source: CGRect, isShelf: Bool, startSide: CGFloat,
                              t: Double, horizontal: Bool = false) -> PullPose {
        let side = isShelf
            ? max(startSide * 0.94,
                  min((horizontal ? source.height : source.width) * 0.85, 260))
            : source.width * 1.3
        // 横向き棚では絵柄が最初から正立しているので向きの回転はしない
        let rotation = horizontal ? 0.0 : (isShelf ? 38.0 : -15.0)
        // 棚の下半分は傾きの符号を反転した経路を通る（shelfPose参照）。
        // 中間姿勢は開始傾きの2/3まで開いた位置にする。固定±60°だと
        // 中央（開始±90°）では1/3開くのに対し、上部・下部
        // （開始∓68°前後）では12%しか開かないまま向きだけ52°回り、
        // 寝たままプロペラのように回る無理な挙動になっていた。
        // 開始傾きに比例させると、どの位置でも第1窓で同じ割合だけ
        // 開きながら回る。Y軸の傾きも開始傾きに比例させる
        let startTiltX = t >= 0 ? 90 - t * 27 : -90 - t * 27
        // 横向き棚はY軸の傾きを開始傾きの2/3まで開き、X軸に少しだけ
        // 倒して斜め姿勢にする（どの位置でも同じ割合だけ開く）
        let startTiltY = t < 0 ? 90 + t * 27 : -90 + t * 27
        let tiltX = horizontal ? -16.0 : (isShelf ? startTiltX * 2 / 3 : -48.0)
        let tiltY = horizontal ? startTiltY * 2 / 3
            : (isShelf ? (t >= 0 ? 22.0 : -22.0) * abs(startTiltX) / 90 : -22.0)
        // 端の項目は中間姿勢が画面からはみ出さないよう中心を止める
        // （詳細位置へ向かう方向への移動になる）
        let centerY = max(source.midY - 16, side / 2 + 12)
        var centerX = source.midX
        if horizontal && screenSize.width > side + 24 {
            centerX = min(max(source.midX, side / 2 + 12),
                          screenSize.width - side / 2 - 12)
        }
        return PullPose(
            frame: CGRect(x: centerX - side / 2, y: centerY - side / 2,
                          width: side, height: side),
            cornerRadius: 6, shadowRadius: 24,
            rotation: rotation, tiltX: tiltX, tiltY: tiltY,
            spineOpacity: 1, subtitleOpacity: 0,
            perspective: 0.35, opacity: 1,
            shadowOpacity: 0.45, shadowY: 14, shelfShade: 0, gloss: 1, strokeOpacity: 0.18)
    }

    /// 詳細ジャケット位置に収まった姿勢
    private func detailPose(target: CGRect) -> PullPose {
        PullPose(frame: target, cornerRadius: 6, shadowRadius: 26,
                 rotation: 0, tiltX: 0, tiltY: 0,
                 spineOpacity: 0, subtitleOpacity: 0,
                 perspective: 0.35, opacity: 1,
                 shadowOpacity: 0.55, shadowY: 16, shelfShade: 0, gloss: 1, strokeOpacity: 0)
    }

    private func pullOut(item: LibraryItem, sourceFrame: CGRect, isShelf: Bool, t: Double,
                         horizontal: Bool = false) {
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
        pullSource = (item, sourceFrame, isShelf, t, horizontal)
        selectedItem = item
        detailJacketHidden = true
        detailReveal = 0
        // 主役の元位置はアニメーションなしで即座に空ける。
        // フェードさせると飛行ジャケットと二重に見える
        pulledKey = item.pullKey
        let startPose = isShelf ? shelfPose(source: sourceFrame, t: t, horizontal: horizontal)
                                : gridPose(source: sourceFrame)
        let spine = spineGeometry(source: sourceFrame, isShelf: isShelf, t: t,
                                  horizontal: horizontal)
        pull = makeFlight(item: item, pose: startPose, isShelf: isShelf,
                          horizontal: horizontal,
                          spineSide: spine.side, spineDepthRatio: spine.depthRatio,
                          spineBackgroundScale: spine.backgroundScale)
        // 第1窓（0〜0.30秒）: 主役は斜め姿勢へ。周囲は表示したまま
        // 開く（周囲を消すのは、画面端のアルバムを戻す際に他の
        // アルバムが上に来て前後が跳ぶ部分だけに限定する）。
        // 開始姿勢は棚の実姿勢なので、瞬間移動せず連続して動き出す
        let diagonal = diagonalPose(source: sourceFrame, isShelf: isShelf,
                                    startSide: startPose.frame.width, t: t,
                                    horizontal: horizontal)
        withAnimation(.easeOut(duration: 0.30)) {
            applyPose(diagonal)
        }
        Task { @MainActor in
            // 第2窓（0.20秒〜）: 回転を正面まで続けながら詳細位置へ収まる。
            // 詳細画面はジャケット到着まで出さない（背景・文字は到着直前に
            // フェードイン）。受け渡しはスプリング完了時に行い、二重に見せない
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard generation == pullGeneration, pull != nil else { return }
            var target = detailJacketBox.frame
            if target == .zero { target = diagonal.frame }
            withAnimation(.easeOut(duration: 0.30).delay(0.35)) {
                detailReveal = 1
            }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) {
                applyPose(detailPose(target: target))
                pullDim = 0
                screen = .detail
            } completion: {
                guard generation == pullGeneration else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    detailJacketHidden = false
                    pull = nil
                }
            }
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
        // 画面端のアルバムは棚本来の前後関係では中央寄りの項目より
        // 後ろにあるため、飛行レイヤー（最前面）から収まった瞬間に
        // 他のアルバムが上に来て前後が跳ぶ。戻りアニメーションの
        // 間ずっと周囲を消しておき、収まって前後関係が棚本来の
        // 順序に戻ってから周囲を戻す。ライブラリが表示される前に
        // アニメーションなしで消しておく（周囲が一瞬見えないように）
        let fadeForEdgeReturn = source.isShelf && abs(source.t) > 0.45
        if fadeForEdgeReturn {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pullFadeOthers = true
            }
        }
        detailJacketHidden = true
        let spine = spineGeometry(source: source.frame, isShelf: source.isShelf,
                                  t: source.t, horizontal: source.horizontal)
        pull = makeFlight(item: source.item,
                          pose: detailPose(target: detailJacketBox.frame),
                          isShelf: source.isShelf, horizontal: source.horizontal,
                          spineSide: spine.side, spineDepthRatio: spine.depthRatio,
                          spineBackgroundScale: spine.backgroundScale)
        // 戻りは入りより速い逆再生。まず斜め姿勢へ浮き上がり、
        // 詳細の背景・文字は消える。中央寄りは周囲を表示したまま
        // 戻し、画面端寄りは戻りの間ずっと周囲を消しておく
        let startPose = source.isShelf
            ? shelfPose(source: source.frame, t: source.t, horizontal: source.horizontal)
            : gridPose(source: source.frame)
        let diagonal = diagonalPose(source: source.frame, isShelf: source.isShelf,
                                    startSide: startPose.frame.width, t: source.t,
                                    horizontal: source.horizontal)
        withAnimation(.easeOut(duration: 0.18)) {
            applyPose(diagonal)
            detailReveal = 0
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard generation == pullGeneration, pull != nil else { return }
            // 棚の実姿勢へ収まる。収まり切ってから元位置の項目と
            // 入れ替える（二重・瞬間移動なし）
            withAnimation(.spring(response: 0.38, dampingFraction: 0.90)) {
                applyPose(startPose)
                pullDim = 0
            } completion: {
                guard generation == pullGeneration else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    pull = nil
                    pulledKey = nil
                    detailJacketHidden = false
                    screen = .library
                }
                if fadeForEdgeReturn {
                    withAnimation(.easeOut(duration: 0.25)) {
                        pullFadeOthers = false
                    }
                }
            }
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


// MARK: - 表紙の傾き（X・Y合成の単一3D回転）

/// 表紙の傾きを Ry(tiltY) * Rx(tiltX) と等価な軸・角度の
/// 単一 rotation3DEffect で掛ける。XとYを別々に重ねると透視が
/// 2回掛かり、背表紙（同じ回転行列を1回の透視で投影）と
/// 回転途中で数ptずれる。角度は AnimatableModifier で
/// 補間中の値を受け取り、軸・角度はその都度合成する。
struct CoverTiltModifier: AnimatableModifier {
    var tiltX: Double
    var tiltY: Double
    var perspective: Double

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(tiltX, AnimatablePair(tiltY, perspective)) }
        set {
            tiltX = newValue.first
            tiltY = newValue.second.first
            perspective = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        let rx = tiltX * .pi / 180
        let ry = tiltY * .pi / 180
        // R = Ry * Rx の軸・角度（クォータニオン合成）
        let qx = (sin(rx / 2), 0.0, 0.0, cos(rx / 2))
        let qy = (0.0, sin(ry / 2), 0.0, cos(ry / 2))
        let q = (qy.3 * qx.0 + qy.1 * qx.2,
                 qy.3 * qx.1 + qy.1 * qx.3,
                 qy.3 * qx.2 - qy.1 * qx.0,
                 qy.3 * qx.3 - qy.1 * qx.1)
        let angle = 2 * acos(min(max(q.3, -1), 1))
        let s = sin(angle / 2)
        let axis: (x: CGFloat, y: CGFloat, z: CGFloat) = s > 1e-9
            ? (CGFloat(q.0 / s), CGFloat(q.1 / s), CGFloat(q.2 / s))
            : (1, 0, 0)
        return content.rotation3DEffect(
            .degrees(angle * 180 / .pi), axis: axis,
            anchor: .center, perspective: perspective)
    }
}

// MARK: - 背表紙の面（表紙と同じ回転行列から計算）

/// 背表紙を、表紙の辺に直角に付いた面として描く。
/// 表紙に掛かる変換（向きの回転 → X軸の傾き → Y軸の傾き）と同じ
/// 回転行列で背表紙の四隅を投影するので、背表紙は表紙と完全に
/// 同じ回転をし、蝶番の辺は全段階で一致する。角度は
/// AnimatableModifier で補間中の値を受け取る。
struct SpineQuadModifier: AnimatableModifier {
    var rotation: Double
    var tiltX: Double
    var tiltY: Double
    var side: CGFloat
    var spineSide: CGFloat // -1=左辺 +1=右辺
    var depthRatio: CGFloat
    var perspective: Double // 表紙のrotation3DEffectと同じ値
    var title: String
    var subtitle: String
    var subtitleOpacity: Double

    var animatableData: AnimatablePair<Double,
        AnimatablePair<Double, AnimatablePair<Double,
            AnimatablePair<Double, Double>>>> {
        get {
            AnimatablePair(rotation,
                AnimatablePair(tiltX,
                    AnimatablePair(tiltY,
                        AnimatablePair(Double(side), perspective))))
        }
        set {
            rotation = newValue.first
            tiltX = newValue.second.first
            tiltY = newValue.second.second.first
            side = CGFloat(newValue.second.second.second.first)
            perspective = newValue.second.second.second.second
        }
    }

    /// 表紙と同じ回転行列 M = Ry(tiltY) * Rx(tiltX) * Rz(rotation) で
    /// ローカル座標（中心原点、zは手前が正）を投影する
    private func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let rz = rotation * .pi / 180
        let rx = tiltX * .pi / 180
        let ry = tiltY * .pi / 180
        // Rz
        var px = x * cos(rz) - y * sin(rz)
        var py = x * sin(rz) + y * cos(rz)
        var pz = z
        // Rx
        let qy = py * cos(rx) - pz * sin(rx)
        let qz = py * sin(rx) + pz * cos(rx)
        py = qy; pz = qz
        // Ry
        let wx = px * cos(ry) + pz * sin(ry)
        let wz = -px * sin(ry) + pz * cos(ry)
        px = wx; pz = wz
        // 表紙の rotation3DEffect(perspective:) に合わせた透視
        let f = 1 / (1 - pz * perspective / max(Double(side), 1))
        let box = Double(side) * 1.6
        return CGPoint(x: box / 2 + px * f, y: box / 2 + py * f)
    }

    /// 開始姿勢で帯幅が棚の帯と一致する厚みを解くための投影計算。
    /// body の project と同じ回転行列・透視を使う（中心原点）
    private static func projectStatic(_ x: Double, _ y: Double, _ z: Double,
                                      rotation: Double, tiltX: Double, tiltY: Double,
                                      side: CGFloat, perspective: Double) -> CGPoint {
        let rz = rotation * .pi / 180
        let rx = tiltX * .pi / 180
        let ry = tiltY * .pi / 180
        var px = x * cos(rz) - y * sin(rz)
        var py = x * sin(rz) + y * cos(rz)
        var pz = z
        let qy = py * cos(rx) - pz * sin(rx)
        let qz = py * sin(rx) + pz * cos(rx)
        py = qy; pz = qz
        let wx = px * cos(ry) + pz * sin(ry)
        let wz = -px * sin(ry) + pz * cos(ry)
        px = wx; pz = wz
        let f = 1 / (1 - pz * perspective / max(Double(side), 1))
        return CGPoint(x: px * f, y: py * f)
    }

    private static func bandMids(rotation: Double, tiltX: Double, tiltY: Double,
                                 side: CGFloat, spineSide: CGFloat, depth: Double,
                                 perspective: Double) -> (hinge: CGPoint, outer: CGPoint) {
        let s = Double(side)
        let hx = Double(spineSide) * s / 2
        func p(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
            projectStatic(x, y, z, rotation: rotation, tiltX: tiltX, tiltY: tiltY,
                          side: side, perspective: perspective)
        }
        let ht = p(hx, -s / 2, 0), hb = p(hx, s / 2, 0)
        let ot = p(hx, -s / 2, -depth), ob = p(hx, s / 2, -depth)
        return (CGPoint(x: (ht.x + hb.x) / 2, y: (ht.y + hb.y) / 2),
                CGPoint(x: (ot.x + ob.x) / 2, y: (ot.y + ob.y) / 2))
    }

    static func bandWidth(rotation: Double, tiltX: Double, tiltY: Double,
                          side: CGFloat, spineSide: CGFloat, depth: Double,
                          perspective: Double) -> Double {
        let mids = bandMids(rotation: rotation, tiltX: tiltX, tiltY: tiltY,
                            side: side, spineSide: spineSide, depth: depth,
                            perspective: perspective)
        return hypot(mids.outer.x - mids.hinge.x, mids.outer.y - mids.hinge.y)
    }

    /// 帯の中心が表紙中心からどれだけずれるか（投影後）。
    /// 横向き棚の帯位置を飛行開始姿勢と一致させるのに使う
    static func bandCenterOffset(rotation: Double, tiltX: Double, tiltY: Double,
                                 side: CGFloat, spineSide: CGFloat, depth: Double,
                                 perspective: Double) -> CGPoint {
        let mids = bandMids(rotation: rotation, tiltX: tiltX, tiltY: tiltY,
                            side: side, spineSide: spineSide, depth: depth,
                            perspective: perspective)
        return CGPoint(x: (mids.hinge.x + mids.outer.x) / 2,
                       y: (mids.hinge.y + mids.outer.y) / 2)
    }

    func body(content: Content) -> some View {
        let s = Double(side)
        let depth = s * Double(depthRatio)
        let hx = Double(spineSide) * s / 2
        // 蝶番の辺（表紙の辺そのもの）と、奥へ depth だけ離れた外側の辺
        let hingeTop = project(hx, -s / 2, 0)
        let hingeBottom = project(hx, s / 2, 0)
        let outerBottom = project(hx, s / 2, -depth)
        let outerTop = project(hx, -s / 2, -depth)
        var quad = Path()
        quad.move(to: hingeTop)
        quad.addLine(to: hingeBottom)
        quad.addLine(to: outerBottom)
        quad.addLine(to: outerTop)
        quad.closeSubpath()
        let hingeMid = CGPoint(x: (hingeTop.x + hingeBottom.x) / 2,
                               y: (hingeTop.y + hingeBottom.y) / 2)
        let outerMid = CGPoint(x: (outerTop.x + outerBottom.x) / 2,
                               y: (outerTop.y + outerBottom.y) / 2)
        let bandWidth = hypot(outerMid.x - hingeMid.x, outerMid.y - hingeMid.y)
        var textAngle = atan2(hingeBottom.y - hingeTop.y,
                              hingeBottom.x - hingeTop.x) * 180 / .pi
        if textAngle > 90 { textAngle -= 180 }
        if textAngle < -90 { textAngle += 180 }
        let center = CGPoint(x: (hingeMid.x + outerMid.x) / 2,
                             y: (hingeMid.y + outerMid.y) / 2)
        // 帯の幅で文字をオン/オフせず、幅に応じて連続的にフェードする
        let textFade = min(max((bandWidth - 4) / 6, 0), 1)
        // 文字の最大幅は蝶番の辺（=表紙の辺）の投影長で固定する。
        // fixedSizeのまま長いタイトルを出すと文字が帯からはみ出し、
        // 回転時に背表紙自体が伸びて見える。帯の中で切り詰める
        let hingeLength = hypot(hingeBottom.x - hingeTop.x,
                                hingeBottom.y - hingeTop.y)
        let textMaxWidth = max(hingeLength - 28, 0)
        // 背景画像の中心を帯の中心に合わせる。棚の帯は画像の
        // 中央の帯を切り取っているので、飛行中も同じ部分が見え、
        // 背景が帯に貼り付いたまま回る（開始・収まりで棚と一致）。
        // 輪郭線は棚に無いので付けない
        let box = s * 1.6
        return content
            .offset(x: center.x - box / 2, y: center.y - box / 2)
            .clipShape(quad)
            .overlay {
                if textFade > 0 {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        Text(subtitle)
                            .font(.caption2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .opacity(subtitleOpacity)
                    }
                    .foregroundStyle(.white.opacity(0.95 * textFade))
                    .frame(width: textMaxWidth)
                    .rotationEffect(.degrees(textAngle))
                    .position(center)
                }
            }
            // 文字も帯の四角形の外へはみ出さないよう最後に切り取る
            .clipShape(quad)
    }
}

// MARK: - 設定

private struct SettingsView: View {
    @ObservedObject var spotify: SpotifyClient
    @Binding var discStyleRaw: String
    @Binding var centerLabelRaw: String
    @Binding var pictureCenterRaw: String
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
                    Text("MusicRainと同じClient ID・Redirect URI（glassrain://callback）がそのまま使えます。v1から更新した場合は一度接続し直してください。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("盤") {
                    Picker("デザイン", selection: $discStyleRaw) {
                        ForEach(DiscStyle.allCases) { style in
                            Text(style.rawValue).tag(style.rawValue)
                        }
                    }
                    Picker("中心ラベル", selection: $centerLabelRaw) {
                        ForEach(CenterLabelStyle.allCases) { style in
                            Text(style.rawValue).tag(style.rawValue)
                        }
                    }
                    Picker("ピクチャーの中心", selection: $pictureCenterRaw) {
                        ForEach(PictureCenterStyle.allCases) { style in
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
                    Text("盤タップで再生/一時停止、盤を回すとスクラッチでシーク、ジャケットタップで前に出ます。左端スワイプで前の画面へ戻れます。")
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
            AmbientBackground(artwork: spotify.artwork, dim: 0.52)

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
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityHint("この位置へシーク")
                                    .accessibilityValue(index == current ? "再生中" : "")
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
            EmptyStateView(icon: "text.quote", title: text,
                           message: "再生中の曲に合わせて歌詞が表示されます。")
            Spacer()
        }
    }
}
