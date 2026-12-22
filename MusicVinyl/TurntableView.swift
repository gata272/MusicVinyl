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

/// ターンテーブル一式（ジャケット・盤・トーンアーム）。
/// 盤タップで再生/一時停止、盤を回すとスクラッチでシーク、
/// ジャケットタップでジャケットが前に出る/戻る。
struct TurntableView: View {
    @ObservedObject var engine: SpinEngine
    var artwork: UIImage?
    var artworkAverage: (r: CGFloat, g: CGFloat, b: CGFloat)?
    var discStyle: DiscStyle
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
    @State private var dragNeedleRatio: CGPoint?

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
                                let pivot = CGPoint(x: pivotRatio.x * s, y: pivotRatio.y * s)
                                let point = CGPoint(x: value.location.x + s * 0.58,
                                                    y: value.location.y)
                                let angle = atan2(point.y - pivot.y, point.x - pivot.x)
                                // アームレスト（83°）付近から内周の溝（約128°）まで。
                                // 上限が小さいと針先が盤の縁（中心から0.42）に届かず、
                                // 最接近でも0.429までしか寄れないため再生が始まらない。
                                let clamped = min(max(angle, 1.35), 2.25)
                                let length = armLengthRatio * s
                                dragNeedleRatio = CGPoint(
                                    x: (pivot.x + cos(clamped) * length) / s,
                                    y: (pivot.y + sin(clamped) * length) / s)
                            }
                            .onEnded { _ in
                                if let drag = dragNeedleRatio {
                                    let center = centerRatio
                                    let dist = hypot(drag.x - center.x, drag.y - center.y)
                                    if dist < radiusRatio { onNeedleDrop() }
                                }
                                dragNeedleRatio = nil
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
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            LinearGradient(colors: [.white.opacity(0.22), .clear, .clear],
                           startPoint: .topLeading, endPoint: .center)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 24, x: 0, y: 14)
        .contentShape(Rectangle())
        .onTapGesture { jacketFront.toggle() }
    }

    // MARK: - 盤

    private func disc(size s: CGFloat) -> some View {
        let center = CGPoint(x: centerRatio.x * s, y: centerRatio.y * s)
        let diameter = radiusRatio * 2 * s
        return ZStack {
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
            return Color(red: 0.45 * brightness, green: 0.16 * brightness, blue: 0.20 * brightness)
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
                let isBand = i % 14 == 13 // 曲間の帯
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(grooveColor(isBand: isBand, index: i)),
                    lineWidth: isBand ? 2.2 : 0.8
                )
                r -= isBand ? 5 : 2.6
                i += 1
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }

    private func grooveColor(isBand: Bool, index: Int) -> Color {
        if style == .whiteMarble {
            return .black.opacity(isBand ? 0.10 : (index % 2 == 0 ? 0.05 : 0.025))
        }
        return .white.opacity(isBand ? 0.035 : (index % 2 == 0 ? 0.035 : 0.018))
    }

    private func label(diameter: CGFloat) -> some View {
        let labelDiameter = diameter * (style == .picture ? 0.26 : 0.46)
        return ZStack {
            switch style {
            case .black, .marble, .whiteMarble:
                // ジャケットの円＋白リング＋円弧文字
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
            case .glitter:
                // 黒ラベルに白文字
                Circle().fill(Color(white: 0.03))
                    .frame(width: labelDiameter, height: labelDiameter)
                labelText(color: .white, labelDiameter: labelDiameter)
            default:
                // ジャケット色の単色ラベルに曲名・アーティスト名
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
            Circle()
                .strokeBorder(.black.opacity(0.35), lineWidth: 1)
                .frame(width: labelDiameter, height: labelDiameter)
            // センターホール
            Circle()
                .fill(Color(white: 0.08))
                .frame(width: diameter * 0.045, height: diameter * 0.045)
        }
        .allowsHitTesting(false)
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
            let center = CGPoint(x: centerRatio.x * s, y: centerRatio.y * s)
            let radius = radiusRatio * s
            let pivot = CGPoint(x: pivotRatio.x * s, y: pivotRatio.y * s)
            let armLength = armLengthRatio * s

            // 溝上の針位置（外周0.92R → 内周0.42R）
            let grooveRadius = radius * (0.97 - 0.55 * engine.progressFraction)
            let groove = needlePoint(center: center, pivot: pivot,
                                     grooveRadius: grooveRadius, armLength: armLength)
            // アームレスト位置（参考どおり管は垂直。針は盤の外、シェルも枠内に収まる）
            let restAngle = 90.0 * .pi / 180
            let rest = CGPoint(x: pivot.x + cos(restAngle) * armLength,
                               y: pivot.y + sin(restAngle) * armLength)
            // 浮き具合→レストへの寄り（小さい浮きでは少しだけ外へ）
            let lift = engine.armLift
            let blend = lift <= 0.55 ? lift * 0.18 : 0.099 + (lift - 0.55) / 0.45 * 0.901
            var needle = CGPoint(
                x: groove.x + (rest.x - groove.x) * blend,
                y: groove.y + (rest.y - groove.y) * blend
            )
            if let drag = dragNeedleRatio {
                needle = CGPoint(x: drag.x * s, y: drag.y * s)
            }
            let armAngle = atan2(needle.y - pivot.y, needle.x - pivot.x)

            // ここから描画のみ変更（幾何・針位置・操作は従来どおり）。
            // スリムで高級感のある実機（Rega / SME系）に寄せ、半透明プレートと
            // ベタ塗り部品を廃止。細いテーパー管＋円筒陰影、精密加工風の
            // 小さな金属ベース、マット黒シェル＋銀の縁ハイライトで材質を出す。
            let u = CGPoint(x: cos(armAngle), y: sin(armAngle))   // 管の向き
            let perp = CGPoint(x: -u.y, y: u.x)                    // 管に直交
            func along(_ base: CGPoint, _ dist: CGFloat, _ side: CGFloat = 0) -> CGPoint {
                CGPoint(x: base.x + u.x * dist + perp.x * side,
                        y: base.y + u.y * dist + perp.y * side)
            }
            func tubePath(from: CGPoint, to: CGPoint,
                          w0: CGFloat, w1: CGFloat) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: from.x - perp.x * w0 / 2,
                                      y: from.y - perp.y * w0 / 2))
                path.addLine(to: CGPoint(x: to.x - perp.x * w1 / 2,
                                         y: to.y - perp.y * w1 / 2))
                path.addLine(to: CGPoint(x: to.x + perp.x * w1 / 2,
                                         y: to.y + perp.y * w1 / 2))
                path.addLine(to: CGPoint(x: from.x + perp.x * w0 / 2,
                                         y: from.y + perp.y * w0 / 2))
                path.closeSubpath()
                return path
            }
            // 円筒の陰影: 暗い縁→鏡面ハイライト帯→中間調→暗い縁
            let silverStops: [Gradient.Stop] = [
                .init(color: Color(white: 0.16), location: 0.0),
                .init(color: Color(white: 0.55), location: 0.18),
                .init(color: Color(white: 0.98), location: 0.34),
                .init(color: Color(white: 0.62), location: 0.55),
                .init(color: Color(white: 0.28), location: 0.85),
                .init(color: Color(white: 0.12), location: 1.0),
            ]
            let matteStops: [Gradient.Stop] = [
                .init(color: Color(white: 0.30), location: 0.0),
                .init(color: Color(white: 0.13), location: 0.35),
                .init(color: Color(white: 0.05), location: 0.75),
                .init(color: Color(white: 0.02), location: 1.0),
            ]
            func fillCylinder(_ ctx: GraphicsContext, from: CGPoint, to: CGPoint,
                              w0: CGFloat, w1: CGFloat, stops: [Gradient.Stop]) {
                let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                let wMid = (w0 + w1) / 2
                ctx.fill(tubePath(from: from, to: to, w0: w0, w1: w1),
                         with: .linearGradient(
                            Gradient(stops: stops),
                            startPoint: CGPoint(x: mid.x - perp.x * wMid / 2,
                                                y: mid.y - perp.y * wMid / 2),
                            endPoint: CGPoint(x: mid.x + perp.x * wMid / 2,
                                              y: mid.y + perp.y * wMid / 2)))
            }

            // ヘッドシェルの幾何（従来と同じ角度。針先がシェル前端近くに来る）
            let shellAngle = armAngle + 0.62
            let h = CGPoint(x: cos(shellAngle), y: sin(shellAngle))
            let q = CGPoint(x: -h.y, y: h.x)
            let shellBack = CGPoint(x: needle.x - h.x * s * 0.088,
                                    y: needle.y - h.y * s * 0.088)
            let shellFront = CGPoint(x: needle.x + h.x * s * 0.018,
                                     y: needle.y + h.y * s * 0.018)
            let shellWB = s * 0.016, shellWF = s * 0.011
            func shellPoint(_ t: CGFloat, _ side: CGFloat) -> CGPoint {
                let cx = shellBack.x + (shellFront.x - shellBack.x) * t
                let cy = shellBack.y + (shellFront.y - shellBack.y) * t
                return CGPoint(x: cx + q.x * side, y: cy + q.y * side)
            }
            var shellPath = Path()
            shellPath.move(to: shellPoint(0, -shellWB))
            shellPath.addLine(to: shellPoint(1, -shellWF))
            shellPath.addLine(to: shellPoint(1, shellWF))
            shellPath.addLine(to: shellPoint(0, shellWB))
            shellPath.closeSubpath()

            // 柔らかい落影（浮くほど遠く・薄く・ぼける）
            let shadowOffset = CGPoint(x: s * (0.008 + lift * 0.014),
                                       y: s * (0.013 + lift * 0.020))
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: s * (0.010 + lift * 0.010)))
                let shadowColor = GraphicsContext.Shading.color(
                    .black.opacity(0.42 - lift * 0.16))
                layer.fill(tubePath(
                    from: CGPoint(x: pivot.x + shadowOffset.x,
                                  y: pivot.y + shadowOffset.y),
                    to: CGPoint(x: needle.x + shadowOffset.x,
                                y: needle.y + shadowOffset.y),
                    w0: s * 0.0115, w1: s * 0.0065), with: shadowColor)
                var shiftedShell = shellPath
                shiftedShell = shiftedShell.applying(
                    CGAffineTransform(translationX: shadowOffset.x,
                                      y: shadowOffset.y))
                layer.fill(shiftedShell, with: shadowColor)
                let baseR = s * 0.046
                layer.fill(Path(ellipseIn: CGRect(
                    x: pivot.x + shadowOffset.x * 0.6 - baseR,
                    y: pivot.y + shadowOffset.y * 0.6 - baseR,
                    width: baseR * 2, height: baseR * 2)), with: shadowColor)
            }

            // カウンターウェイト（支点の反対側。細い軸＋マット黒の円筒＋銀リング）
            fillCylinder(context, from: pivot, to: along(pivot, -s * 0.085),
                         w0: s * 0.008, w1: s * 0.008, stops: silverStops)
            fillCylinder(context, from: along(pivot, -s * 0.048),
                         to: along(pivot, -s * 0.088),
                         w0: s * 0.042, w1: s * 0.042, stops: matteStops)
            var weightRing = Path()
            weightRing.move(to: along(pivot, -s * 0.053, -s * 0.021))
            weightRing.addLine(to: along(pivot, -s * 0.053, s * 0.021))
            context.stroke(weightRing, with: .color(Color(white: 0.82)),
                           style: StrokeStyle(lineWidth: s * 0.003, lineCap: .butt))

            // 主管: 細く、先細り。鏡面ハイライト線を1本だけ重ねる
            let tubeEnd = along(needle, -s * 0.012)
            fillCylinder(context, from: pivot, to: tubeEnd,
                         w0: s * 0.0115, w1: s * 0.0065, stops: silverStops)
            var specular = Path()
            specular.move(to: along(pivot, 0, -s * 0.0019))
            specular.addLine(to: CGPoint(x: tubeEnd.x - perp.x * s * 0.0011,
                                         y: tubeEnd.y - perp.y * s * 0.0011))
            context.stroke(specular, with: .color(.white.opacity(0.9)),
                           style: StrokeStyle(lineWidth: max(1, s * 0.0016),
                                              lineCap: .round))

            // シェル手前の銀カラー（細いリング1つだけ）
            fillCylinder(context, from: along(needle, -s * 0.030),
                         to: along(needle, -s * 0.018),
                         w0: s * 0.013, w1: s * 0.013, stops: silverStops)

            // ヘッドシェル: スリムなマット黒＋上縁の細いハイライト＋銀ネジ2点
            let shellMid = shellPoint(0.5, 0)
            context.fill(shellPath, with: .linearGradient(
                Gradient(stops: matteStops),
                startPoint: CGPoint(x: shellMid.x - q.x * shellWB,
                                    y: shellMid.y - q.y * shellWB),
                endPoint: CGPoint(x: shellMid.x + q.x * shellWB,
                                  y: shellMid.y + q.y * shellWB)))
            var shellEdge = Path()
            shellEdge.move(to: shellPoint(0, -shellWB))
            shellEdge.addLine(to: shellPoint(1, -shellWF))
            context.stroke(shellEdge, with: .color(Color(white: 0.78).opacity(0.8)),
                           style: StrokeStyle(lineWidth: max(1, s * 0.0014),
                                              lineCap: .round))
            for t in [CGFloat(0.35), CGFloat(0.62)] {
                let c = shellPoint(t, 0)
                let r = s * 0.0035
                context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r,
                                                    width: r * 2, height: r * 2)),
                             with: .color(Color(white: 0.75)))
            }
            // フィンガーリフト: 細い銀線＋丸い先端
            let liftBase = shellPoint(0.8, -s * 0.012)
            let liftTip = CGPoint(x: liftBase.x - q.x * s * 0.030 + h.x * s * 0.010,
                                  y: liftBase.y - q.y * s * 0.030 + h.y * s * 0.010)
            var fingerLift = Path()
            fingerLift.move(to: liftBase)
            fingerLift.addLine(to: liftTip)
            context.stroke(fingerLift, with: .color(Color(white: 0.85)),
                           style: StrokeStyle(lineWidth: s * 0.0035, lineCap: .round))
            let tipR = s * 0.004
            context.fill(Path(ellipseIn: CGRect(x: liftTip.x - tipR,
                                                y: liftTip.y - tipR,
                                                width: tipR * 2, height: tipR * 2)),
                         with: .color(Color(white: 0.88)))
            // 針先
            let stylusR = s * 0.003
            context.fill(Path(ellipseIn: CGRect(x: needle.x - stylusR,
                                                y: needle.y - stylusR,
                                                width: stylusR * 2,
                                                height: stylusR * 2)),
                         with: .color(Color(white: 0.94)))

            // 支点ベース: 小さな精密加工金属。同心リング＋ブラッシュド弧＋
            // 外周ローレット＋ドームキャップ。大きなプレートは置かない
            let rings: [(CGFloat, Double)] = [
                (0.046, 0.35), (0.042, 0.55), (0.036, 0.25),
                (0.030, 0.60), (0.023, 0.19), (0.017, 0.69),
            ]
            for (ratio, white) in rings {
                let r = s * ratio
                context.fill(Path(ellipseIn: CGRect(x: pivot.x - r, y: pivot.y - r,
                                                    width: r * 2, height: r * 2)),
                             with: .color(Color(white: white)))
            }
            for i in 0..<26 {
                let r = s * (0.024 + 0.018 * CGFloat(i % 5) / 4)
                let start = Angle.degrees(Double((i * 47) % 360))
                var arc = Path()
                arc.addArc(center: pivot, radius: r, startAngle: start,
                           endAngle: start + .degrees(70), clockwise: false)
                context.stroke(arc,
                               with: .color(Color(white: 0.47 + Double((i * 37) % 90) / 255)
                                            .opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }
            for i in 0..<48 {
                let a = Double(i) / 48 * 2 * .pi
                var tick = Path()
                tick.move(to: CGPoint(x: pivot.x + cos(a) * s * 0.042,
                                      y: pivot.y + sin(a) * s * 0.042))
                tick.addLine(to: CGPoint(x: pivot.x + cos(a) * s * 0.046,
                                         y: pivot.y + sin(a) * s * 0.046))
                context.stroke(tick, with: .color(Color(white: 0.16)),
                               style: StrokeStyle(lineWidth: 1, lineCap: .butt))
            }
            let domeR = s * 0.011
            context.fill(Path(ellipseIn: CGRect(x: pivot.x - domeR,
                                                y: pivot.y - domeR,
                                                width: domeR * 2, height: domeR * 2)),
                         with: .radialGradient(
                            Gradient(colors: [Color(white: 0.98),
                                              Color(white: 0.62),
                                              Color(white: 0.30)]),
                            center: CGPoint(x: pivot.x - domeR * 0.35,
                                            y: pivot.y - domeR * 0.35),
                            startRadius: 0, endRadius: domeR * 1.7))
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
            return Color(red: 0.45 * brightness, green: 0.16 * brightness, blue: 0.20 * brightness)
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
                let isBand = i % 14 == 13 // 曲間の帯
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(grooveColor(isBand: isBand, index: i)),
                    lineWidth: isBand ? 2.2 : 0.8
                )
                r -= isBand ? 5 : 2.6
                i += 1
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }

    private func grooveColor(isBand: Bool, index: Int) -> Color {
        if style == .whiteMarble {
            return .black.opacity(isBand ? 0.10 : (index % 2 == 0 ? 0.05 : 0.025))
        }
        return .white.opacity(isBand ? 0.035 : (index % 2 == 0 ? 0.035 : 0.018))
    }

    private func label(diameter: CGFloat) -> some View {
        let labelDiameter = diameter * (style == .picture ? 0.26 : 0.46)
        return ZStack {
            switch style {
            case .black, .marble, .whiteMarble:
                // ジャケットの円＋白リング＋円弧文字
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
            case .glitter:
                // 黒ラベルに白文字
                Circle().fill(Color(white: 0.03))
                    .frame(width: labelDiameter, height: labelDiameter)
                labelText(color: .white, labelDiameter: labelDiameter)
            default:
                // ジャケット色の単色ラベルに曲名・アーティスト名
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
            Circle()
                .strokeBorder(.black.opacity(0.35), lineWidth: 1)
                .frame(width: labelDiameter, height: labelDiameter)
            // センターホール
            Circle()
                .fill(Color(white: 0.08))
                .frame(width: diameter * 0.045, height: diameter * 0.045)
        }
        .allowsHitTesting(false)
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
            let center = CGPoint(x: centerRatio.x * s, y: centerRatio.y * s)
            let radius = radiusRatio * s
            let pivot = CGPoint(x: pivotRatio.x * s, y: pivotRatio.y * s)
            let armLength = armLengthRatio * s

            // 溝上の針位置（外周0.92R → 内周0.42R）
            let grooveRadius = radius * (0.97 - 0.55 * engine.progressFraction)
            let groove = needlePoint(center: center, pivot: pivot,
                                     grooveRadius: grooveRadius, armLength: armLength)
            // アームレスト位置（参考どおり管は垂直。針は盤の外、シェルも枠内に収まる）
            let restAngle = 90.0 * .pi / 180
            let rest = CGPoint(x: pivot.x + cos(restAngle) * armLength,
                               y: pivot.y + sin(restAngle) * armLength)
            // 浮き具合→レストへの寄り（小さい浮きでは少しだけ外へ）
            let lift = engine.armLift
            let blend = lift <= 0.55 ? lift * 0.18 : 0.099 + (lift - 0.55) / 0.45 * 0.901
            var needle = CGPoint(
                x: groove.x + (rest.x - groove.x) * blend,
                y: groove.y + (rest.y - groove.y) * blend
            )
            if let drag = dragNeedleRatio {
                needle = CGPoint(x: drag.x * s, y: drag.y * s)
            }
            let armAngle = atan2(needle.y - pivot.y, needle.x - pivot.x)

            // 支点プレート（半透明の縦長オーバル。右端が枠内に収まる幅）
            let plateRect = CGRect(x: pivot.x - s * 0.145, y: pivot.y - s * 0.105,
                                   width: s * 0.215, height: s * 0.27)
            context.fill(Path(ellipseIn: plateRect),
                         with: .color(.black.opacity(0.22)))
            context.fill(Path(ellipseIn: plateRect),
                         with: .color(.white.opacity(0.06)))
            context.stroke(Path(ellipseIn: plateRect),
                           with: .color(.white.opacity(0.14)), lineWidth: 1)

            // 影
            let shadowOffset = CGPoint(x: 3 + lift * 9, y: 5 + lift * 13)
            var shadowPath = Path()
            shadowPath.move(to: CGPoint(x: pivot.x + shadowOffset.x, y: pivot.y + shadowOffset.y))
            shadowPath.addLine(to: CGPoint(x: needle.x + shadowOffset.x, y: needle.y + shadowOffset.y))
            context.stroke(shadowPath, with: .color(.black.opacity(0.30 - lift * 0.10)),
                           style: StrokeStyle(lineWidth: 6, lineCap: .round))

            // 銀の直管
            var armPath = Path()
            armPath.move(to: pivot)
            armPath.addLine(to: needle)
            context.stroke(armPath, with: .color(Color(white: 0.42)),
                           style: StrokeStyle(lineWidth: s * 0.014, lineCap: .round))
            context.stroke(armPath, with: .color(Color(white: 0.86)),
                           style: StrokeStyle(lineWidth: s * 0.010, lineCap: .round))
            var highlightPath = Path()
            highlightPath.move(to: CGPoint(x: pivot.x - 1, y: pivot.y - 1))
            highlightPath.addLine(to: CGPoint(x: needle.x - 1, y: needle.y - 1))
            context.stroke(highlightPath, with: .color(.white.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

            // 両端の黒カラー
            for (from, to) in [(pivot, CGPoint(x: pivot.x + cos(armAngle) * s * 0.055,
                                               y: pivot.y + sin(armAngle) * s * 0.055)),
                               (CGPoint(x: needle.x - cos(armAngle) * s * 0.055,
                                        y: needle.y - sin(armAngle) * s * 0.055), needle)] {
                var collar = Path()
                collar.move(to: from)
                collar.addLine(to: to)
                context.stroke(collar, with: .color(Color(white: 0.05)),
                               style: StrokeStyle(lineWidth: s * 0.024, lineCap: .butt))
            }

            // 黒ヘッドシェル（斜め）＋フィンガーリフト
            var shell = context
            shell.translateBy(x: needle.x, y: needle.y)
            shell.rotate(by: .radians(armAngle + 0.62))
            let shellRect = CGRect(x: -s * 0.115, y: -s * 0.028,
                                   width: s * 0.135, height: s * 0.056)
            shell.fill(Path(roundedRect: shellRect, cornerRadius: 5),
                       with: .color(Color(white: 0.05)))
            // フィンガーリフトは参考画像どおり、シェルの下端から右側へ出す
            var liftPath = Path()
            liftPath.move(to: CGPoint(x: s * 0.020, y: -s * 0.020))
            liftPath.addLine(to: CGPoint(x: s * 0.004, y: -s * 0.068))
            shell.stroke(liftPath, with: .color(Color(white: 0.08)),
                         style: StrokeStyle(lineWidth: s * 0.012, lineCap: .round))

            // 支点の黒ハウジング（横長の四角＋上の円柱）
            var housing = context
            housing.translateBy(x: pivot.x, y: pivot.y)
            housing.rotate(by: .radians(armAngle - .pi / 2))
            let housingRect = CGRect(x: -s * 0.115, y: -s * 0.038,
                                     width: s * 0.160, height: s * 0.076)
            housing.fill(Path(roundedRect: housingRect, cornerRadius: 4),
                         with: .color(Color(white: 0.05)))
            let cylRect = CGRect(x: -s * 0.105, y: -s * 0.078,
                                 width: s * 0.075, height: s * 0.040)
            housing.fill(Path(roundedRect: cylRect, cornerRadius: 3),
                         with: .color(Color(white: 0.04)))
        }
        .frame(width: s, height: s)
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
