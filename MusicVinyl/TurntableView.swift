import SwiftUI

enum DiscStyle: String, CaseIterable, Identifiable {
    case auto = "おまかせ"
    case black = "ブラック"
    case glitter = "グリッター"
    case splatter = "スプラッター"
    case marble = "マーブル"
    case whiteMarble = "ホワイトマーブル"
    case color = "カラー"
    case picture = "ピクチャー"
    var id: String { rawValue }

    /// おまかせ時は曲ごとに模様が決まる（同じ曲では同じ模様）
    func resolved(seed: UInt64) -> DiscStyle {
        guard self == .auto else { return self }
        let styles: [DiscStyle] = [.black, .glitter, .splatter, .marble, .whiteMarble, .color]
        return styles[Int(seed % UInt64(styles.count))]
    }
}

/// 盤の中心ラベルの表示。模様とは別に決められる
enum CenterLabelStyle: String, CaseIterable, Identifiable {
    case auto = "模様に合わせる"
    case text = "文字"
    case jacket = "ジャケット画像"
    var id: String { rawValue }
}

/// ピクチャー盤の中心の表示
enum PictureCenterStyle: String, CaseIterable, Identifiable {
    case full = "全面ジャケット"
    case black = "中央を真っ黒"
    case text = "文字"
    var id: String { rawValue }
}

/// ターンテーブル一式（ジャケット・盤・トーンアーム）。
/// 盤タップで再生/一時停止、盤を回すとスクラッチでシーク、
/// ジャケットタップでジャケットが前に出る/戻る。
struct TurntableView: View {
    @ObservedObject var engine: SpinEngine
    var artwork: UIImage?
    var artworkAverage: (r: CGFloat, g: CGFloat, b: CGFloat)?
    var discStyle: DiscStyle
    var centerLabelStyle: CenterLabelStyle = .auto
    var pictureCenterStyle: PictureCenterStyle = .full
    var trackTitle: String = ""
    var trackArtist: String = ""
    var albumName: String = ""
    /// 模様の種（曲IDのハッシュ）。曲ごとに模様が変わる
    var patternSeed: UInt64 = 0
    var showJacket: Bool
    @Binding var jacketFront: Bool
    var onTapDisc: () -> Void
    /// 盤を回した総角度（度、正=時計回り=早送り方向）
    var onScrub: (Double) -> Void
    /// 針を盤に載せた時に呼ばれる（再生開始）
    var onNeedleDrop: () -> Void = {}
    /// 針を盤から離した時に呼ばれる（一時停止）
    var onNeedleLift: () -> Void = {}
    @State private var dragNeedleRatio: CGPoint?
    /// 掴んだ瞬間の「アーム角度 − 指の角度」。これを保持して
    /// ドラッグ開始時にアームが指の位置へ瞬間移動しないようにする
    @State private var dragGrabOffset: Double?

    @State private var scrubOffset: Double = 0
    @State private var dragStartAngle: Double?
    @State private var dragLastAngle: Double = 0
    @State private var dragMoved: CGFloat = 0
    @State private var dragStartTime = Date()

    private var style: DiscStyle { discStyle.resolved(seed: patternSeed) }

    // ジオメトリ（辺Sに対する割合）。針は盤右側の溝を外周から内周へ進む。
    private let centerRatio = CGPoint(x: 0.45, y: 0.52)
    private let radiusRatio: CGFloat = 0.42
    private let pivotRatio = CGPoint(x: 0.90, y: 0.10)
    private let armLengthRatio: CGFloat = 0.62

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                deck(size: s)
                if showJacket, !jacketFront {
                    jacket(size: s * 0.82)
                        .rotationEffect(.degrees(-1.5))
                        .offset(x: -s * 0.24, y: -s * 0.06)
                }
                disc(size: s)
                tonearm(size: s)
                    .allowsHitTesting(false)
                Color.clear
                    .frame(width: s * 0.42, height: s)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                let point = CGPoint(x: (value.location.x + s * 0.58) / s,
                                                    y: value.location.y / s)
                                let touchAngle = atan2(point.y - pivotRatio.y,
                                                       point.x - pivotRatio.x)
                                // 掴んだ瞬間のアーム角度との差を保持する。
                                // 指の角度をそのままアーム角度にすると、
                                // 支点付近や盤右側を触った瞬間にアームが
                                // その角度へ瞬間移動してしまう。
                                if dragGrabOffset == nil {
                                    let base = baseNeedleRatio()
                                    let armAngle = atan2(base.y - pivotRatio.y,
                                                         base.x - pivotRatio.x)
                                    dragGrabOffset = armAngle - touchAngle
                                }
                                // アームレスト（90°、盤外）から外縁の帯の
                                // 内側（約103°、中心から約0.85R）まで。
                                let target = touchAngle + (dragGrabOffset ?? 0)
                                let clamped = min(max(target, .pi / 2), 1.80)
                                dragNeedleRatio = CGPoint(
                                    x: pivotRatio.x + cos(clamped) * armLengthRatio,
                                    y: pivotRatio.y + sin(clamped) * armLengthRatio)
                            }
                            .onEnded { _ in
                                if let drag = dragNeedleRatio {
                                    let dist = hypot(drag.x - centerRatio.x,
                                                     drag.y - centerRatio.y)
                                    // 離した位置から滑らかに定位置へ移るよう、
                                    // 現在の浮き具合をエンジンへ引き継ぐ。
                                    // これがないと離した瞬間に溝位置へ戻ってしまう。
                                    let lift = liftForNeedleRatio(drag)
                                    if dist < radiusRatio {
                                        engine.holdArm(liftTarget: 0, fromLift: lift)
                                        onNeedleDrop()
                                    } else {
                                        engine.holdArm(liftTarget: 1, fromLift: lift)
                                        onNeedleLift()
                                    }
                                }
                                dragNeedleRatio = nil
                                dragGrabOffset = nil
                            }
                    )
                if showJacket, jacketFront {
                    jacket(size: s * 0.72)
                        .rotationEffect(.degrees(-2))
                        .offset(x: -s * 0.10, y: -s * 0.02)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(width: s, height: s)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.55, dampingFraction: 0.82), value: jacketFront)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    // MARK: - 筐体

    /// ターンテーブルの天板。ジャケットと盤をひとつの製品として
    /// まとめ、背景のぼかしから浮かせる。操作は受けない。
    private func deck(size s: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: s * 0.055, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(white: 0.15), Color(white: 0.075), Color(white: 0.05)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .overlay(
                // 上縁の細い光
                RoundedRectangle(cornerRadius: s * 0.055, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.03)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
            )
            .overlay(alignment: .topLeading) {
                // 電源ランプ（唯一の強調色、小さく）
                Circle()
                    .fill(MVTheme.accent)
                    .frame(width: 5, height: 5)
                    .shadow(color: MVTheme.accent.opacity(0.8), radius: 4)
                    .padding(s * 0.035)
            }
            .shadow(color: .black.opacity(0.55), radius: s * 0.06, y: s * 0.03)
            .frame(width: s * 0.985, height: s * 0.985)
            .allowsHitTesting(false)
    }

    // MARK: - ジャケット

    private func jacket(size: CGFloat) -> some View {
        Group {
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(white: 0.16)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.18))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
        }
        .frame(width: size, height: size)
        .jacketFinish()
        .overlay(alignment: .leading) {
            // 背表紙側の折り目。立てかけた紙ジャケットの厚みを出す
            LinearGradient(colors: [.black.opacity(0.38), .white.opacity(0.10), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: size * 0.045)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.60), radius: 28, x: 0, y: 16)
        .contentShape(Rectangle())
        .onTapGesture { jacketFront.toggle() }
    }

    // MARK: - 盤

    private func disc(size s: CGFloat) -> some View {
        let center = CGPoint(x: centerRatio.x * s, y: centerRatio.y * s)
        let diameter = radiusRatio * 2 * s
        return ZStack {
            // プラッターのマットと盤の落影。盤が浮いて見えないよう
            // 盤より一回り大きい静かな円を敷く（回転しない）
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.16), Color(white: 0.07)],
                        center: UnitPoint(x: 0.42, y: 0.38),
                        startRadius: diameter * 0.1, endRadius: diameter * 0.56
                    )
                )
                .frame(width: diameter * 1.055, height: diameter * 1.055)
                .overlay(
                    Circle().strokeBorder(.white.opacity(0.09), lineWidth: 1)
                        .frame(width: diameter * 1.055, height: diameter * 1.055)
                )
                .shadow(color: .black.opacity(0.65), radius: diameter * 0.055,
                        x: 0, y: diameter * 0.035)
                .allowsHitTesting(false)
            // 回る部分
            ZStack {
                discBaseFramed(diameter: diameter)
                pattern(diameter: diameter)
                grooves(diameter: diameter)
                label(diameter: diameter)
            }
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(engine.angle + scrubOffset))


            Circle()
                .fill(AngularGradient(stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: .white.opacity(0.14), location: 0.10),
                    .init(color: .clear, location: 0.22),
                    .init(color: .clear, location: 0.50),
                    .init(color: .white.opacity(0.10), location: 0.60),
                    .init(color: .clear, location: 0.72),
                    .init(color: .clear, location: 1.00)], center: .center))
                .frame(width: diameter, height: diameter)
                .blendMode(.screen)
                .allowsHitTesting(false)
            // 斜めの柔らかい反射帯。光源は左上ひとつに統一する
            Circle()
                .fill(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.10), location: 0),
                        .init(color: .white.opacity(0.02), location: 0.30),
                        .init(color: .clear, location: 0.52),
                        .init(color: .black.opacity(0.14), location: 1),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: diameter, height: diameter)
                .blendMode(.screen)
                .allowsHitTesting(false)
            // 外周の縁の光（上側だけ明るい）
            Circle()
                .strokeBorder(
                    AngularGradient(stops: [
                        .init(color: .white.opacity(0.05), location: 0),
                        .init(color: .black.opacity(0.55), location: 0.25),
                        .init(color: .white.opacity(0.05), location: 0.50),
                        .init(color: .white.opacity(0.34), location: 0.75),
                        .init(color: .white.opacity(0.05), location: 1),
                    ], center: .center),
                    lineWidth: 1.5)
                .frame(width: diameter, height: diameter)
                .allowsHitTesting(false)
            Circle()
                .strokeBorder(.black.opacity(0.7), lineWidth: 1.5)
                .frame(width: diameter, height: diameter)
                .allowsHitTesting(false)

            // スピンドル
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.92), Color(white: 0.45)],
                        center: UnitPoint(x: 0.35, y: 0.35),
                        startRadius: 1, endRadius: diameter * 0.035
                    )
                )
                .frame(width: diameter * 0.045, height: diameter * 0.045)
                .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
                .allowsHitTesting(false)
        }
        .frame(width: s, height: s)
        .contentShape(Circle().inset(by: -diameter * 0.02).path(in: CGRect(
            x: center.x - diameter / 2, y: center.y - diameter / 2,
            width: diameter, height: diameter
        )))
        .gesture(discGesture(size: s, center: center))
    }

    @ViewBuilder
    private func discBase(diameter: CGFloat) -> some View {
        switch style {
        case .black, .glitter:
            Circle().fill(
                RadialGradient(
                    colors: [Color(white: 0.13), Color(white: 0.045)],
                    center: .center, startRadius: diameter * 0.1, endRadius: diameter * 0.5
                )
            )
        case .color, .marble:
            Circle().fill(
                RadialGradient(
                    colors: [tintColor(brightness: 0.92), tintColor(brightness: 0.55)],
                    center: .center, startRadius: diameter * 0.1, endRadius: diameter * 0.5
                )
            )
        case .splatter:
            // 半透明のクリア盤にジャケット色が透ける
            ZStack {
                Circle().fill(tintColor(brightness: 1.05).opacity(0.42))
                if let artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: diameter, height: diameter)
                        .blur(radius: 30)
                        .opacity(0.45)
                        .clipShape(Circle())
                }
                Circle().fill(.white.opacity(0.14))
            }
        case .whiteMarble:
            Circle().fill(
                RadialGradient(
                    colors: [Color(white: 0.96), Color(white: 0.84)],
                    center: .center, startRadius: diameter * 0.1, endRadius: diameter * 0.5
                )
            )
        case .picture:
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
            } else {
                Circle().fill(Color(white: 0.10))
            }
        case .auto:
            Circle().fill(Color(white: 0.08))
        }
    }

    private func discBaseFramed(diameter: CGFloat) -> some View {
        discBase(diameter: diameter)
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
    }

    /// 模様レイヤー（曲IDを種にした決定的な疑似乱数で描く）
    @ViewBuilder
    private func pattern(diameter: CGFloat) -> some View {
        switch style {
        case .glitter:
            glitter(diameter: diameter)
        case .splatter, .color:
            splatter(diameter: diameter)
        case .marble:
            marbleBlobs(diameter: diameter)
        case .whiteMarble:
            marbleWisps(diameter: diameter)
        default:
            EmptyView()
        }
    }

    private func makeRandom(seedOffset: UInt64) -> () -> Double {
        var seed = patternSeed &+ seedOffset &* 0x9E3779B97F4A7C15
        if seed == 0 { seed = 0x2545F4914F6CDD1D }
        return {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 100000) / 100000
        }
    }

    /// 黒盤に銀ラメ
    private func glitter(diameter: CGFloat) -> some View {
        Canvas { context, size in
            let rand = makeRandom(seedOffset: 1)
            for _ in 0..<2600 {
                let angle = rand() * 2 * .pi
                let r = sqrt(rand()) * diameter * 0.49
                let p = CGPoint(x: size.width / 2 + cos(angle) * r,
                                y: size.height / 2 + sin(angle) * r)
                let d = 0.6 + rand() * 1.7
                context.fill(
                    Path(ellipseIn: CGRect(x: p.x, y: p.y, width: d, height: d)),
                    with: .color(.white.opacity(0.14 + rand() * 0.55))
                )
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .allowsHitTesting(false)
    }

    /// 色盤に黒い有機ブロブ（牛柄マーブル）
    private func marbleBlobs(diameter: CGFloat) -> some View {
        Canvas { context, size in
            let rand = makeRandom(seedOffset: 2)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for _ in 0..<20 {
                let angle = rand() * 2 * .pi
                let dist = (0.22 + rand() * 0.26) * diameter
                let blobCenter = CGPoint(x: center.x + cos(angle) * dist,
                                         y: center.y + sin(angle) * dist)
                let baseR = diameter * (0.035 + rand() * 0.075)
                // 重なった円で有機的な形にする
                for _ in 0..<7 {
                    let a = rand() * 2 * .pi
                    let d = rand() * baseR * 0.9
                    let r = baseR * (0.45 + rand() * 0.65)
                    let rect = CGRect(x: blobCenter.x + cos(a) * d - r,
                                      y: blobCenter.y + sin(a) * d - r,
                                      width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect),
                                 with: .color(Color(white: 0.06).opacity(0.92)))
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .allowsHitTesting(false)
    }

    /// 白盤に灰色の筋（ホワイトマーブル）
    private func marbleWisps(diameter: CGFloat) -> some View {
        Canvas { context, size in
            let rand = makeRandom(seedOffset: 3)
            for _ in 0..<90 {
                var path = Path()
                var point = CGPoint(x: rand() * size.width, y: rand() * size.height)
                path.move(to: point)
                for _ in 0..<4 {
                    let control = CGPoint(x: point.x + (rand() - 0.5) * diameter * 0.5,
                                          y: point.y + (rand() - 0.5) * diameter * 0.5)
                    point = CGPoint(x: point.x + (rand() - 0.5) * diameter * 0.7,
                                    y: point.y + (rand() - 0.5) * diameter * 0.7)
                    path.addQuadCurve(to: point, control: control)
                }
                context.stroke(
                    path,
                    with: .color(Color(white: 0.42).opacity(0.05 + rand() * 0.13)),
                    style: StrokeStyle(lineWidth: 0.6 + rand() * 1.8, lineCap: .round)
                )
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .allowsHitTesting(false)
    }

    private func tintColor(brightness: CGFloat) -> Color {
        guard let c = artworkAverage else {
            return Color(red: 0.14 * brightness, green: 0.30 * brightness, blue: 0.55 * brightness)
        }
        // 彩度を少し上げて盤らしい色に
        let maxC = max(c.r, c.g, c.b, 0.001)
        let boost: CGFloat = 1.25
        func adj(_ v: CGFloat) -> Double {
            Double(min(1, (maxC + (v - maxC) * boost)) * brightness)
        }
        return Color(red: adj(c.r), green: adj(c.g), blue: adj(c.b))
    }

    private func grooves(diameter: CGFloat) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = diameter * 0.485
            let inner = diameter * (style == .picture ? 0.13 : 0.20)
            // 溝
            var r = outer
            var i = 0
            while r > inner {
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(grooveColor(index: i)),
                    lineWidth: 0.8
                )
                r -= 2.6
                i += 1
            }
            // リードイン（外周）とランアウト（ラベル手前）の太い溝
            for ringR in [diameter * 0.492, inner + diameter * 0.012] {
                let rect = CGRect(x: center.x - ringR, y: center.y - ringR,
                                  width: ringR * 2, height: ringR * 2)
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(style == .whiteMarble
                                 ? .black.opacity(0.16) : .white.opacity(0.10)),
                    lineWidth: 1.4
                )
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }

    private func grooveColor(index: Int) -> Color {
        if style == .whiteMarble {
            return .black.opacity(index % 2 == 0 ? 0.05 : 0.025)
        }
        return .white.opacity(index % 2 == 0 ? 0.035 : 0.018)
    }

    /// 中心ラベル。ピクチャーは専用設定、それ以外は中心ラベル設定
    /// （模様に合わせる場合は従来どおり模様ごとに決まる）
    private func label(diameter: CGFloat) -> some View {
        let isPicture = style == .picture
        let labelDiameter = diameter * (isPicture ? 0.26 : 0.46)
        // ピクチャー全面ジャケットは中心ラベルなし（センターホールだけ）
        let showLabel = !(isPicture && pictureCenterStyle == .full)
        return ZStack {
            if showLabel {
                if isPicture {
                    if pictureCenterStyle == .black {
                        Circle().fill(Color(white: 0.03))
                            .frame(width: labelDiameter, height: labelDiameter)
                    } else {
                        textLabel(labelDiameter: labelDiameter)
                    }
                } else {
                    switch centerLabelStyle {
                    case .jacket:
                        jacketLabel(labelDiameter: labelDiameter)
                    case .text:
                        textLabel(labelDiameter: labelDiameter)
                    case .auto:
                        switch style {
                        case .black, .marble, .whiteMarble:
                            jacketLabel(labelDiameter: labelDiameter)
                        default:
                            textLabel(labelDiameter: labelDiameter)
                        }
                    }
                }
                // 紙ラベルの同心円の刷り目と、上の光
                ForEach([CGFloat(0.96), CGFloat(0.88)], id: \.self) { ratio in
                    Circle()
                        .strokeBorder(.black.opacity(0.13), lineWidth: 0.8)
                        .frame(width: labelDiameter * ratio,
                               height: labelDiameter * ratio)
                }
                Circle()
                    .fill(LinearGradient(colors: [.white.opacity(0.13), .clear],
                                         startPoint: .top, endPoint: .center))
                    .frame(width: labelDiameter, height: labelDiameter)
                    .blendMode(.screen)
                Circle()
                    .strokeBorder(.black.opacity(0.35), lineWidth: 1)
                    .frame(width: labelDiameter, height: labelDiameter)
            }
            // センターホール（内側の影つき）
            Circle()
                .fill(Color(white: 0.08))
                .frame(width: diameter * 0.045, height: diameter * 0.045)
                .overlay(
                    Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1)
                        .frame(width: diameter * 0.045, height: diameter * 0.045)
                )
        }
        .allowsHitTesting(false)
    }

    /// ジャケットの円＋円弧文字のラベル
    @ViewBuilder
    private func jacketLabel(labelDiameter: CGFloat) -> some View {
        Circle().fill(tintColor(brightness: 0.55))
            .frame(width: labelDiameter, height: labelDiameter)
        if let artwork {
            Image(uiImage: artwork)
                .resizable()
                .scaledToFill()
                .frame(width: labelDiameter * 0.80, height: labelDiameter * 0.80)
                .clipShape(Circle())
        } else {
            Circle().fill(tintColor(brightness: 0.9))
                .frame(width: labelDiameter * 0.80, height: labelDiameter * 0.80)
        }
        CurvedText(text: trackArtist, radius: labelDiameter * 0.465,
                   fontSize: max(6, labelDiameter * 0.052), flip: false)
            .foregroundStyle(.black.opacity(0.72))
        CurvedText(text: albumName, radius: labelDiameter * 0.465,
                   fontSize: max(6, labelDiameter * 0.052), flip: true)
            .foregroundStyle(.black.opacity(0.72))
    }

    /// 曲名・アーティスト名の文字ラベル
    /// （グリッターは黒ラベルに白文字、それ以外はジャケット色の単色）
    @ViewBuilder
    private func textLabel(labelDiameter: CGFloat) -> some View {
        if style == .glitter {
            Circle().fill(Color(white: 0.03))
                .frame(width: labelDiameter, height: labelDiameter)
            labelText(color: .white, labelDiameter: labelDiameter)
        } else {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [tintColor(brightness: 1.0), tintColor(brightness: 0.78)],
                        center: .center, startRadius: 2, endRadius: labelDiameter * 0.5
                    )
                )
                .frame(width: labelDiameter, height: labelDiameter)
            Circle()
                .strokeBorder(.black.opacity(0.25), lineWidth: 1)
                .frame(width: labelDiameter * 0.92, height: labelDiameter * 0.92)
            labelText(color: labelTextColor, labelDiameter: labelDiameter)
        }
    }

    private var labelTextColor: Color {
        guard let c = artworkAverage else { return .white }
        let luminance = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b
        return luminance > 0.62 ? .black.opacity(0.8) : .white
    }

    private func labelText(color: Color, labelDiameter: CGFloat) -> some View {
        VStack(spacing: labelDiameter * 0.30) {
            Text(trackTitle)
                .font(.system(size: max(9, labelDiameter * 0.105), weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(trackArtist)
                .font(.system(size: max(7, labelDiameter * 0.072), weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .foregroundStyle(color)
        .frame(width: labelDiameter * 0.82)
    }

    /// 放射スプラッター（クリア盤に色と白が飛ぶ）
    private func splatter(diameter: CGFloat) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let rand = makeRandom(seedOffset: 4)
            for _ in 0..<520 {
                let angle = rand() * 2 * .pi
                let r0 = diameter * (0.20 + rand() * 0.10)
                let r1 = diameter * (0.32 + rand() * 0.17)
                var path = Path()
                path.move(to: CGPoint(x: center.x + cos(angle) * r0, y: center.y + sin(angle) * r0))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * r1, y: center.y + sin(angle) * r1))
                let isWhite = rand() < 0.55
                let color = isWhite
                    ? Color.white.opacity(0.18 + rand() * 0.42)
                    : tintColor(brightness: 1.05).opacity(0.35 + rand() * 0.5)
                context.stroke(
                    path,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 0.8 + rand() * 2.4, lineCap: .round)
                )
            }
            // 飛沫の点
            for _ in 0..<160 {
                let angle = rand() * 2 * .pi
                let r = diameter * (0.22 + rand() * 0.27)
                let p = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                let d = 1 + rand() * 4
                context.fill(
                    Path(ellipseIn: CGRect(x: p.x, y: p.y, width: d, height: d)),
                    with: .color(tintColor(brightness: 1.05).opacity(0.4 + rand() * 0.5))
                )
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .allowsHitTesting(false)
    }

    // MARK: - 盤ジェスチャ（タップ=再生/停止、回す=スクラッチ）

    private func discGesture(size s: CGFloat, center: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let angle = atan2(value.location.y - center.y, value.location.x - center.x) * 180 / .pi
                if dragStartAngle == nil {
                    dragStartAngle = angle
                    dragLastAngle = angle
                    dragMoved = 0
                    dragStartTime = Date()
                    scrubOffset = 0
                }
                dragMoved = max(dragMoved, hypot(value.translation.width, value.translation.height))
                if dragMoved > 10 {
                    engine.isScrubbing = true
                    var delta = angle - dragLastAngle
                    if delta > 180 { delta -= 360 }
                    if delta < -180 { delta += 360 }
                    scrubOffset += delta
                }
                dragLastAngle = angle
            }
            .onEnded { _ in
                let wasScrub = engine.isScrubbing
                let total = scrubOffset
                engine.isScrubbing = false
                dragStartAngle = nil
                if wasScrub, abs(total) > 4 {
                    engine.rotate(by: total)
                    scrubOffset = 0
                    onScrub(total)
                } else {
                    scrubOffset = 0
                    if dragMoved < 10, Date().timeIntervalSince(dragStartTime) < 0.4 {
                        onTapDisc()
                    }
                }
            }
    }

    // MARK: - トーンアーム

    private func tonearm(size s: CGFloat) -> some View {
        Canvas { context, _ in
            let pivot = CGPoint(x: pivotRatio.x * s, y: pivotRatio.y * s)
            let armLength = armLengthRatio * s

            let lift = engine.armLift
            let base = baseNeedleRatio()
            var needle = CGPoint(x: base.x * s, y: base.y * s)
            if let drag = dragNeedleRatio {
                needle = CGPoint(x: drag.x * s, y: drag.y * s)
            }
            let armAngle = atan2(needle.y - pivot.y, needle.x - pivot.x)

            // ここから描画のみ変更（幾何・針位置・操作は従来どおり）。
            // ユーザー参照画像どおりのシンプル構成: 黒ハウジング＋銀管＋
            // 黒シェルの3要素だけ。装飾は付けず、銀管の円筒グラデーションと
            // 黒部品の弱い上縁ハイライト、柔らかい落影で質感だけ残す。
            let u = CGPoint(x: cos(armAngle), y: sin(armAngle))   // 管の向き
            let perp = CGPoint(x: -u.y, y: u.x)
            // ローカル座標: a=支点から管方向、b=停止時に右へ
            func pt(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
                CGPoint(x: pivot.x + u.x * a - perp.x * b,
                        y: pivot.y + u.y * a - perp.y * b)
            }
            // ローカル座標 (x=b, y=a) の図形を画面座標へ
            let armTransform = CGAffineTransform(
                a: -perp.x, b: -perp.y, c: u.x, d: u.y,
                tx: pivot.x, ty: pivot.y)
            func localRect(a0: CGFloat, b0: CGFloat, a1: CGFloat, b1: CGFloat,
                           radius: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: b0, y: a0,
                                         width: b1 - b0, height: a1 - a0),
                     cornerRadius: radius)
                    .applying(armTransform)
            }
            let armLengthPt = armLength
            let black = Color(white: 0.07)
            // 銀管の円筒陰影（控えめ）
            let silverStops: [Gradient.Stop] = [
                .init(color: Color(white: 0.38), location: 0.0),
                .init(color: Color(white: 0.78), location: 0.20),
                .init(color: Color(white: 0.99), location: 0.36),
                .init(color: Color(white: 0.66), location: 0.62),
                .init(color: Color(white: 0.34), location: 1.0),
            ]

            // ヘッドシェルの幾何（従来と同じ角度。針先がシェル前端近く）
            let shellAngle = armAngle + 0.62
            let h = CGPoint(x: cos(shellAngle), y: sin(shellAngle))
            let q = CGPoint(x: -h.y, y: h.x)
            // シェル全体を管の軸側へ0.016s寄せ、カラーと重ねて
            // 隙間なくつなげる（針先の計算座標は不変、描画のみ）
            let shellOrigin = CGPoint(x: needle.x + perp.x * s * 0.016,
                                      y: needle.y + perp.y * s * 0.016)
            let shellTransform = CGAffineTransform(
                a: q.x, b: q.y, c: h.x, d: h.y,
                tx: shellOrigin.x, ty: shellOrigin.y)
            // シェルは素朴な角丸長方形（先細りなし。
            // 幅0.045s=管0.020sの約2.2倍、長さ0.115s。
            // 管との接点がシェルの後ろ寄りになるよう、シェル全体を
            // 前へ0.023sずらし、接点から前へ長く伸びる形にした。
            // 針先として計算する座標は不変）
            let shellBackY = -s * 0.072
            let shellFrontY = s * 0.043
            let shellHalf = s * 0.0225
            let shell = Path(roundedRect: CGRect(
                x: -shellHalf, y: shellBackY,
                width: shellHalf * 2, height: shellFrontY - shellBackY),
                cornerRadius: s * 0.005)
            let shellPath = shell.applying(shellTransform)
            // カラー先端とシェル後端をつなぐ楔形の接合部。
            // シェルが斜めに付くため生じる隙間（切り欠き）を埋め、
            // 管→カラー→シェルが連続して見えるようにする
            func shellPoint(_ t: CGFloat, _ lat: CGFloat) -> CGPoint {
                CGPoint(x: shellOrigin.x + h.x * t + q.x * lat,
                        y: shellOrigin.y + h.y * t + q.y * lat)
            }
            var junction = Path()
            junction.move(to: pt(armLengthPt - s * 0.036, -s * 0.013))
            junction.addLine(to: pt(armLengthPt - s * 0.036, s * 0.013))
            junction.addLine(to: shellPoint(shellBackY, shellHalf))
            junction.addLine(to: shellPoint(shellBackY, -shellHalf))
            junction.closeSubpath()

            // 背景に溶ける薄い楕円プレート（参照画像どおり）
            let plate = Path(ellipseIn: CGRect(
                x: -s * 0.088, y: -s * 0.095,
                width: s * 0.136, height: s * 0.230))
                .applying(armTransform)
            context.fill(plate, with: .color(.white.opacity(0.05)))
            context.stroke(plate, with: .color(.black.opacity(0.10)),
                           style: StrokeStyle(lineWidth: 1))

            // 柔らかい落影（浮くほど遠く・薄く・ぼける）
            let shadowOffset = CGPoint(x: s * (0.008 + lift * 0.012),
                                       y: s * (0.013 + lift * 0.018))
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: s * (0.009 + lift * 0.009)))
                let shadowColor = GraphicsContext.Shading.color(
                    .black.opacity(0.40 - lift * 0.15))
                let shift = CGAffineTransform(translationX: shadowOffset.x,
                                              y: shadowOffset.y)
                layer.fill(localRect(a0: s * 0.0, b0: -s * 0.010,
                                     a1: armLengthPt - s * 0.04, b1: s * 0.010,
                                     radius: s * 0.010).applying(shift),
                           with: shadowColor)
                layer.fill(localRect(a0: -s * 0.045, b0: -s * 0.085,
                                     a1: s * 0.030, b1: s * 0.030,
                                     radius: s * 0.008).applying(shift),
                           with: shadowColor)
                layer.fill(junction.applying(shift), with: shadowColor)
                layer.fill(shellPath.applying(shift), with: shadowColor)
            }

            // 銀管（太さ一定・まっすぐ）
            let tubeMid = pt(armLengthPt / 2, 0)
            context.fill(localRect(a0: s * 0.020, b0: -s * 0.010,
                                   a1: armLengthPt - s * 0.050, b1: s * 0.010,
                                   radius: s * 0.004),
                         with: .linearGradient(
                            Gradient(stops: silverStops),
                            startPoint: CGPoint(x: tubeMid.x + perp.x * s * 0.010,
                                                y: tubeMid.y + perp.y * s * 0.010),
                            endPoint: CGPoint(x: tubeMid.x - perp.x * s * 0.010,
                                              y: tubeMid.y - perp.y * s * 0.010)))

            // 短い黒カラー（両端）
            context.fill(localRect(a0: s * 0.028, b0: -s * 0.013,
                                   a1: s * 0.068, b1: s * 0.013,
                                   radius: s * 0.004),
                         with: .color(black))
            // シェル側カラーは2段（細い段＋太い段、参照どおり）
            context.fill(localRect(a0: armLengthPt - s * 0.105, b0: -s * 0.009,
                                   a1: armLengthPt - s * 0.078, b1: s * 0.009,
                                   radius: s * 0.003),
                         with: .color(black))
            context.fill(localRect(a0: armLengthPt - s * 0.082, b0: -s * 0.013,
                                   a1: armLengthPt - s * 0.036, b1: s * 0.013,
                                   radius: s * 0.004),
                         with: .color(black))

            // 支点: 黒い角丸長方形ハウジング＋小さな円筒キャップだけ
            context.fill(localRect(a0: -s * 0.045, b0: -s * 0.085,
                                   a1: s * 0.030, b1: s * 0.030,
                                   radius: s * 0.008),
                         with: .color(black))
            context.fill(localRect(a0: -s * 0.072, b0: -s * 0.068,
                                   a1: -s * 0.043, b1: -s * 0.016,
                                   radius: s * 0.004),
                         with: .color(Color(white: 0.04)))
            // ごく弱い上縁ハイライト
            var housingEdge = Path()
            housingEdge.move(to: pt(-s * 0.043, -s * 0.078))
            housingEdge.addLine(to: pt(-s * 0.043, s * 0.023))
            context.stroke(housingEdge, with: .color(.white.opacity(0.16)),
                           style: StrokeStyle(lineWidth: 1, lineCap: .round))

            // 接合部＋ヘッドシェル: 黒い長方形だけ（装飾なし、フィンガーリフトなし）
            context.fill(junction, with: .color(black))
            context.fill(shellPath, with: .color(black))
        }
        .frame(width: s, height: s)
    }

    /// 溝上の針位置（割合座標）。外縁の帯0.95R → 0.85R。
    /// 進行で少し内側へ動くが、ラベルには近づかない。
    private func grooveNeedleRatio() -> CGPoint {
        let grooveRadius = radiusRatio * (0.95 - 0.10 * engine.progressFraction)
        return needlePoint(center: centerRatio, pivot: pivotRatio,
                           grooveRadius: grooveRadius, armLength: armLengthRatio)
    }

    /// アームレスト位置（割合座標。管は垂直、針は盤の外）
    private func restNeedleRatio() -> CGPoint {
        CGPoint(x: pivotRatio.x, y: pivotRatio.y + armLengthRatio)
    }

    /// 浮き具合→レストへの寄り（小さい浮きでは少しだけ外へ）
    private func blend(forLift lift: Double) -> Double {
        lift <= 0.55 ? lift * 0.18 : 0.099 + (lift - 0.55) / 0.45 * 0.901
    }

    /// ドラッグしていない時の針位置（割合座標）
    private func baseNeedleRatio() -> CGPoint {
        let groove = grooveNeedleRatio()
        let rest = restNeedleRatio()
        let blend = blend(forLift: engine.armLift)
        return CGPoint(x: groove.x + (rest.x - groove.x) * blend,
                       y: groove.y + (rest.y - groove.y) * blend)
    }

    /// 針位置から浮き具合を逆算する（ドラッグを離した位置から
    /// 滑らかに定位置へ移すための引き継ぎ用）
    private func liftForNeedleRatio(_ needle: CGPoint) -> Double {
        let groove = grooveNeedleRatio()
        let rest = restNeedleRatio()
        let dx = rest.x - groove.x
        let dy = rest.y - groove.y
        let lengthSq = dx * dx + dy * dy
        guard lengthSq > 0 else { return engine.armLift }
        let t = min(1, max(0, ((needle.x - groove.x) * dx
                               + (needle.y - groove.y) * dy) / lengthSq))
        return t <= 0.099 ? t / 0.18 : 0.55 + (t - 0.099) / 0.901 * 0.45
    }

    /// 盤中心からgrooveRadius、支点からarmLengthの交点（盤の右側）
    private func needlePoint(center: CGPoint, pivot: CGPoint,
                             grooveRadius: CGFloat, armLength: CGFloat) -> CGPoint {
        let dx = pivot.x - center.x
        let dy = pivot.y - center.y
        let d = hypot(dx, dy)
        let a = (d * d + grooveRadius * grooveRadius - armLength * armLength) / (2 * d)
        let h = sqrt(max(0, grooveRadius * grooveRadius - a * a))
        let ux = dx / d
        let uy = dy / d
        let bx = center.x + a * ux
        let by = center.y + a * uy
        // 盤の右側の交点
        return CGPoint(x: bx - h * uy, y: by + h * ux)
    }
}

/// ラベルの白リングに沿う円弧文字
struct CurvedText: View {
    var text: String
    var radius: CGFloat
    var fontSize: CGFloat
    var flip: Bool // trueで下側の弧

    var body: some View {
        let chars = Array(text.prefix(42))
        let step = fontSize * 0.78 / max(radius, 1) // 1文字分の角度（ラジアン）
        ZStack {
            ForEach(Array(chars.enumerated()), id: \.offset) { index, char in
                let offset = (Double(index) - Double(chars.count - 1) / 2) * step
                let angle = flip ? (Double.pi / 2 - offset) : (-Double.pi / 2 + offset)
                Text(String(char))
                    .font(.system(size: fontSize, weight: .medium))
                    .rotationEffect(.radians(flip ? angle - Double.pi / 2 : angle + Double.pi / 2))
                    .offset(x: cos(angle) * radius, y: sin(angle) * radius)
            }
        }
    }
}
