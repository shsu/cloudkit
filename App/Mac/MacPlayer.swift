import AVKit
import Observation
import SwiftUI

struct PlayerView: View {
    let model: VaultModel
    let item: Item

    var body: some View {
        PlayerHost(model: model, item: item) { PlayerControls(item: item, player: $0, store: model.store) }
    }
}

/// What the buttons below the video and the Playback menu do.
@Observable final class PlayerState {
    static let speeds: [Float] = [1, 1.25, 1.5]
    let player: AVPlayer
    var isPlaying = false
    private(set) var speed: Float = 1

    init(_ player: AVPlayer) { self.player = player }

    private var duration: Double { player.currentItem?.duration.seconds ?? .nan }

    func playOrPause() {
        if isPlaying {
            player.pause()
            return
        }
        if player.currentTime().seconds >= duration { player.seek(to: .zero) }
        player.play()
    }

    func skip(_ seconds: Double) {
        let target = skipTarget(from: player.currentTime().seconds, by: seconds, duration: duration)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    func setSpeed(_ new: Float) {
        speed = new
        player.defaultRate = new  // used by every later play()
        if isPlaying { player.rate = new }
    }
}

private struct PlayerControls: View {
    let item: Item
    let store: CloudStore
    @State private var state: PlayerState
    @State private var problem: String?

    init(item: Item, player: AVPlayer, store: CloudStore) {
        (self.item, self.store) = (item, store)
        _state = State(initialValue: PlayerState(player))
    }

    var body: some View {
        VStack(spacing: 0) {
            SystemPlayer(player: state.player)
                .overlay {
                    if item.media == .audio {
                        VStack(spacing: 12) {
                            Image(systemName: "waveform").font(.system(size: 80)).accessibilityHidden(true)
                            Text(item.name)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .overlay { if let problem { ContentUnavailableView("Can’t Play This File", systemImage: "play.slash", description: Text(problem)) } }
            LoadedBar(item: item, store: store)
            HStack(spacing: 24) {
                Button("Back 30 seconds", systemImage: "gobackward.30") { state.skip(-30) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button(state.isPlaying ? "Pause" : "Play", systemImage: state.isPlaying ? "pause.fill" : "play.fill") { state.playOrPause() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Forward 30 seconds", systemImage: "goforward.30") { state.skip(30) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Forward 60 seconds", systemImage: "goforward.60") { state.skip(60) }.keyboardShortcut(.rightArrow, modifiers: .shift)
                Button("\(state.speed.formatted())×") { state.setSpeed(PlayerState.speeds.first { $0 > state.speed } ?? 1) }
                    .labelStyle(.titleOnly)
                    .monospacedDigit()
                    .accessibilityLabel("Speed").accessibilityValue("\(state.speed.formatted()) times")
                // The whole window, because locking couldn't close a full screen of the system's player.
                Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { NSApp.keyWindow?.toggleFullScreen(nil) }
            }
            .labelStyle(.iconOnly)
            .font(.title)
            .buttonStyle(.plain)
            .padding()
        }
        .foregroundStyle(.white)
        .focusedSceneValue(state)
        .onReceive(state.player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { state.isPlaying = $0 != .paused }
        .onReceive(state.player.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main)) {
            if $0 == .failed { showProblem() }
        }
        .onAppear { if state.player.currentItem == nil { showProblem() } }
    }

    private func showProblem() { problem = state.player.currentItem?.error?.localizedDescription ?? "Export it to open it in another app." }
}

/// SwiftUI's `VideoPlayer` can't be told to keep the title of a video out of Control Center.
private struct SystemPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = QuietPlayerView()
        view.updatesNowPlayingInfoCenter = false  // before it gets the player
        view.controlsStyle = .floating
        view.speeds = []  // the button below has them
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }

    /// With the keyboard focus, its arrow keys would step single frames instead of skipping.
    private final class QuietPlayerView: AVPlayerView {
        override var acceptsFirstResponder: Bool { false }
    }
}
