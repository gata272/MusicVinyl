import SwiftUI

/// 動きのトークン（2026-12-22 振り付け基準）。
/// 全部同じ曲線・同じ時間にしないための階層:
/// 押下は速く小さく、画面遷移は入りが丁寧で出が速い、背景は長く静かに。
enum Motion {
    /// 押下フィードバック（100〜160ms相当）
    static let press = Animation.easeOut(duration: 0.12)
    /// 押下からの戻り。少しだけ弾んで止まる
    static let pressRelease = Animation.spring(response: 0.32, dampingFraction: 0.62)
    /// タブ・小要素・状態切替（125〜200ms相当）
    static let small = Animation.spring(response: 0.32, dampingFraction: 0.86)
    /// 画面の入り（主役。減速して行き過ぎなし）
    static let screenIn = Animation.spring(response: 0.42, dampingFraction: 1.0)
    /// 画面の出・戻り（入りの2/3程度の速さ）
    static let screenOut = Animation.spring(response: 0.28, dampingFraction: 1.0)
    /// 背景ジャケットなど脇役の長いクロスフェード
    static let ambient = Animation.easeOut(duration: 0.9)
}

/// 押した瞬間に少し縮み、離すと弾んで戻るボタン。
/// 触り心地の主役は押下の即時反応で、戻りにだけ余韻を付ける。
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(configuration.isPressed ? Motion.press : Motion.pressRelease,
                       value: configuration.isPressed)
    }
}

/// 画面上の実測フレームを保持する箱。書き込みで再描画を起こさない。
final class FrameBox {
    var frame: CGRect = .zero
}

extension LibraryItem {
    /// アルバム/プレイリストでIDが重なっても区別できるキー
    var pullKey: String { "\(kind.rawValue):\(id)" }
}

/// タップされた要素の実測フレーム（全体座標）を渡すラッパー。
/// 棚から抜き出すアニメーションの開始位置に使う。
struct PullSource<Content: View>: View {
    var onTap: (CGRect) -> Void
    var accessibilityLabelText: String? = nil
    var accessibilityHintText: String? = nil
    @State private var box = FrameBox()
    @ViewBuilder var content: Content

    init(onTap: @escaping (CGRect) -> Void,
         accessibilityLabel: String? = nil,
         accessibilityHint: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.onTap = onTap
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityHintText = accessibilityHint
        self.content = content()
    }

    var body: some View {
        content
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { box.frame = geo.frame(in: .global) }
                        .onChange(of: geo.frame(in: .global)) { _, newFrame in
                            box.frame = newFrame
                        }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onTap(box.frame) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabelText ?? "")
            .accessibilityHint(accessibilityHintText ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap(box.frame) }
    }
}
