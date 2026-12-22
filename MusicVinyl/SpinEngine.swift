import Foundation
import QuartzCore
import SwiftUI

/// レコードの回転とトーンアームの動きを、実機のターンテーブルらしく
/// 慣性つきで駆動するエンジン。
/// - 再生開始: ゆっくり回り始めて定速へ（スピンアップ）
/// - 一時停止: 惰性で減速して止まる（スピンダウン）、針は少し浮く
/// - 曲なし: 針がアームレストへ戻る
/// - 曲が変わった瞬間: 針が一度浮いて外周へ戻る
@MainActor
final class SpinEngine: ObservableObject {
    /// 盤の回転角（度、0..<360）
    @Published private(set) var angle: Double = 0
    /// 針の浮き具合 0=盤上 / 0.55=曲変更で浮上 / 1=アームレスト（一時停止・曲なし）
    @Published private(set) var armLift: Double = 1
    /// 再生位置の割合 0...1（針が外周から内周へ進む）
    @Published private(set) var progressFraction: Double = 0

    /// 定速時の回転速度（度/秒）。33⅓rpm = 200、45rpm = 270
    var targetDegreesPerSecond: Double = 200

    private var velocity: Double = 0
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    private var isPlaying = false
    private var hasTrack = false
    private var trackID: String?
    private var progressMs = 0
    private var durationMs = 0
    private var fetchedAt = Date()
    /// 曲変更直後に針を浮かせる残り時間
    private var cueLiftRemaining: TimeInterval = 0
    /// 盤を指で回している間は自動回転を止める
    var isScrubbing = false
    /// アームをドラッグで離した直後の浮き目標の上書き。
    /// Spotify側の再生状態が追いつくまで保持し、離した位置から
    /// 定位置へ滑らかに移す（溝位置へ瞬間移動させない）。
    private var armLiftOverride: Double?
    private var armLiftOverrideRemaining: TimeInterval = 0

    /// ドラッグを離した位置の浮き具合から、目標へ滑らかに移す
    func holdArm(liftTarget: Double, fromLift: Double) {
        armLift = fromLift
        armLiftOverride = liftTarget
        armLiftOverrideRemaining = 3
    }

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy { [weak self] timestamp in
            Task { @MainActor in self?.tick(timestamp: timestamp) }
        }, selector: #selector(DisplayLinkProxy.fire(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTimestamp = 0
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    /// Spotify側の状態を受け取る。曲が変わったら針を浮かせて外周へ戻す。
    func update(track: TrackInfo?) {
        if let track {
            if track.id != trackID, trackID != nil {
                cueLiftRemaining = 0.9
            }
            trackID = track.id
            hasTrack = true
            isPlaying = track.isPlaying
            // 再生状態が上書き目標に追いついたら通常判定へ戻す
            if let override = armLiftOverride, track.isPlaying == (override == 0) {
                armLiftOverride = nil
            }
            progressMs = track.progressMs
            durationMs = track.durationMs
            fetchedAt = track.fetchedAt
        } else {
            trackID = nil
            hasTrack = false
            isPlaying = false
        }
    }

    /// 指で盤を回した分だけ回転角を進める（スクラッチ）
    func rotate(by degrees: Double) {
        angle = (angle + degrees).truncatingRemainder(dividingBy: 360)
        if angle < 0 { angle += 360 }
    }

    private func tick(timestamp: CFTimeInterval) {
        if lastTimestamp == 0 {
            lastTimestamp = timestamp
            return
        }
        let dt = min(0.05, timestamp - lastTimestamp)
        lastTimestamp = timestamp

        // 回転: 目標速度へ指数関数的に近づく（慣性）
        let target = (isPlaying && !isScrubbing) ? targetDegreesPerSecond : 0
        let tau = target > velocity ? 1.1 : 1.9 // 上がりは速め、止まりは長め
        velocity += (target - velocity) * (1 - exp(-dt / tau))
        if abs(velocity) < 0.05, target == 0 { velocity = 0 }
        if !isScrubbing {
            angle = (angle + velocity * dt).truncatingRemainder(dividingBy: 360)
            if angle < 0 { angle += 360 }
        }

        // 針の浮き
        if cueLiftRemaining > 0 { cueLiftRemaining -= dt }
        if armLiftOverrideRemaining > 0 {
            armLiftOverrideRemaining -= dt
            if armLiftOverrideRemaining <= 0 { armLiftOverride = nil }
        }
        let liftTarget: Double
        if let override = armLiftOverride {
            liftTarget = override
        } else if !hasTrack {
            liftTarget = 1
        } else if cueLiftRemaining > 0 {
            liftTarget = 0.55
        } else if isPlaying {
            liftTarget = 0
        } else {
            // 一時停止: 針が盤から外れてアームレストへ戻る
            liftTarget = 1
        }
        armLift += (liftTarget - armLift) * (1 - exp(-dt / 0.45))
        if abs(armLift - liftTarget) < 0.001 { armLift = liftTarget }

        // 再生位置（取得時刻から補間）
        if hasTrack, durationMs > 0 {
            var current = Double(progressMs)
            if isPlaying {
                current += Date().timeIntervalSince(fetchedAt) * 1000
            }
            progressFraction = min(1, max(0, current / Double(durationMs)))
        } else {
            progressFraction = 0
        }
    }
}

/// CADisplayLinkのターゲット保持用プロキシ（エンジン自体を保持させない）
private final class DisplayLinkProxy: NSObject {
    private let handler: (CFTimeInterval) -> Void
    init(handler: @escaping (CFTimeInterval) -> Void) { self.handler = handler }
    @objc func fire(_ link: CADisplayLink) { handler(link.timestamp) }
}
