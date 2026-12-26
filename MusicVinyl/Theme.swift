import SwiftUI

/// 共通トークン。色は白と黒を基調に、強い色は暖かい琥珀1色だけ。
/// 盤とジャケットの色が主役なので、操作部品は静かに保つ。
enum MVTheme {
    /// 唯一の強調色（針先の灯りのような暖かい琥珀）
    static let accent = Color(red: 0.91, green: 0.70, blue: 0.42)
    /// ガラス部品の輪郭
    static let glassStroke = Color.white.opacity(0.18)
    /// 静かな面の輪郭
    static let hairline = Color.white.opacity(0.10)
    /// ジャケットの角丸（全画面で統一）
    static let jacketRadius: CGFloat = 6
    /// 浮遊操作部品のタップ領域
    static let tapSize: CGFloat = 44
}

/// ジャケットを大きくぼかした環境背景。
/// 上に弱い光、下に深い影を置いて、盤が照明の下にある奥行きを作る。
/// ぼかしは静止画にだけ掛かる（アニメーションさせない）。
struct AmbientBackground: View {
    var artwork: UIImage?
    /// 全体の暗さ（0〜1）
    var dim: Double = 0.45
    /// ジャケット色の濃さ
    var artworkOpacity: Double = 0.55

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .overlay {
                if let artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .saturation(1.15)
                        .blur(radius: 70)
                        .opacity(artworkOpacity)
                        .transition(.opacity)
                }
            }
            .overlay {
                // 上からの照明と下への沈み
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.07), location: 0),
                        .init(color: .black.opacity(dim * 0.55), location: 0.38),
                        .init(color: .black.opacity(dim + 0.28), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            }
            .overlay {
                // 四隅を落とすビネット
                RadialGradient(
                    colors: [.clear, .black.opacity(0.42)],
                    center: UnitPoint(x: 0.5, y: 0.42),
                    startRadius: 180, endRadius: 640
                )
                .ignoresSafeArea()
            }
            .clipped()
    }
}

/// 浮遊する丸いガラスボタン（上部バー等）。タップ領域は44pt。
struct GlassCircleModifier: ViewModifier {
    var foreground: Color = .white

    func body(content: Content) -> some View {
        content
            .foregroundStyle(foreground)
            .frame(width: MVTheme.tapSize, height: MVTheme.tapSize)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(MVTheme.glassStroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
    }
}

extension View {
    func glassCircle(foreground: Color = .white) -> some View {
        modifier(GlassCircleModifier(foreground: foreground))
    }

    /// ジャケット面の光沢と輪郭。棚・飛行中と描画を一致させる必要のある
    /// 場所では使わず、静止したジャケットにだけ掛ける。
    func jacketFinish(radius: CGFloat = MVTheme.jacketRadius) -> some View {
        self
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.20), location: 0),
                        .init(color: .white.opacity(0.04), location: 0.32),
                        .init(color: .clear, location: 0.55),
                        .init(color: .black.opacity(0.16), location: 1),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    /// 左端からのスワイプで戻る。ボタンを増やさずに戻り道を短くする。
    /// スクロールと競合しないよう、開始位置が左端24pt以内で
    /// 横移動が縦移動を大きく上回った時だけ発火する。
    func edgeSwipeBack(_ action: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard value.startLocation.x < 24,
                          value.translation.width > 72,
                          abs(value.translation.height) < 56 else { return }
                    action()
                }
        )
    }
}

/// 空状態・未接続・取得失敗の共通表示。
/// アイコンは盤のモチーフで統一し、説明は一文だけ。
struct EmptyStateView: View {
    var icon: String
    var title: String
    var message: String
    var buttonTitle: String? = nil
    var foreground: Color = .white
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(foreground.opacity(0.08))
                    .frame(width: 76, height: 76)
                Circle()
                    .strokeBorder(foreground.opacity(0.16), lineWidth: 1)
                    .frame(width: 76, height: 76)
                Circle()
                    .strokeBorder(foreground.opacity(0.10), lineWidth: 1)
                    .frame(width: 54, height: 54)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(foreground.opacity(0.85))
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(foreground)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(foreground.opacity(0.62))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            if let buttonTitle, let action {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(foreground == .white ? .black : .white)
                        .padding(.horizontal, 24)
                        .frame(minHeight: MVTheme.tapSize)
                        .background(foreground, in: Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
