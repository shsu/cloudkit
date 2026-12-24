import AVKit
import SwiftUI

struct PlayerView: View {
    let model: VaultModel
    let item: Item

    var body: some View {
        PlayerHost(model: model, item: item) { PlayerControls(item: item, player: $0, store: model.store) }
    }
}

private struct PlayerControls: View {
    let item: Item
    let player: AVPlayer
    let store: CloudStore
    private static let speeds: [Float] = [1, 1.25, 1.5]
    @State private var isPlaying = false
    @State private var speed: Float = 1
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            VideoPlayer(player: player) {
                if item.media == .audio {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform").font(.system(size: 80)).accessibilityHidden(true)
                        Text(item.name)
                    }
                }
            }
            .overlay { if let problem { ContentUnavailableView("Can’t Play This File", systemImage: "play.slash", description: Text(problem)) } }
            LoadedBar(item: item, store: store)
            HStack(spacing: 24) {
                Button("Back 30 seconds", systemImage: "gobackward.30") { skip(-30) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill", action: playOrPause).keyboardShortcut(
                    .space, modifiers: [])
                Button("Forward 30 seconds", systemImage: "goforward.30") { skip(30) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Forward 60 seconds", systemImage: "goforward.60") { skip(60) }.keyboardShortcut(.rightArrow, modifiers: .shift)
                Button("\(speed.formatted())×") { setSpeed(Self.speeds.first { $0 > speed } ?? 1) }
                    .labelStyle(.titleOnly)
                    .monospacedDigit()
                    .accessibilityLabel("Speed").accessibilityValue("\(speed.formatted()) times")
            }
            .labelStyle(.iconOnly)
            .font(.title)
            .buttonStyle(.plain)
            .padding()
        }
        .foregroundStyle(.white)
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { isPlaying = $0 != .paused }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main)) {
            if $0 == .failed { showProblem() }
        }
        .onAppear { if player.currentItem == nil { showProblem() } }
    }

    private func showProblem() { problem = player.currentItem?.error?.localizedDescription ?? "Export it on your Mac to open it in another app." }

    private var duration: Double { player.currentItem?.duration.seconds ?? .nan }

    private func playOrPause() {
        if isPlaying {
            player.pause()
            return
        }
        if player.currentTime().seconds >= duration { player.seek(to: .zero) }
        player.play()
    }

    private func skip(_ seconds: Double) {
        let target = skipTarget(from: player.currentTime().seconds, by: seconds, duration: duration)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private func setSpeed(_ new: Float) {
        speed = new
        player.defaultRate = new  // used by every later play()
        if isPlaying { player.rate = new }
    }
}
