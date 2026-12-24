import AVFoundation
import SwiftUI

struct PlayerView: View {
    let model: VaultModel
    let item: Item

    var body: some View {
        PlayerHost(model: model, item: item) { PlayerControls(model: model, item: item, player: $0) }
    }
}

private struct PlayerControls: View {
    let model: VaultModel
    let item: Item
    let player: AVPlayer
    private static let speeds: [Float] = [1, 1.25, 1.5]
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    @State private var status = AVPlayer.TimeControlStatus.paused
    @State private var isReady = false
    @State private var problem: String?
    @State private var speed: Float = 1
    /// Resets by itself when the finger lifts and when the system cancels the touch.
    @GestureState private var isHolding = false
    /// What holding does, for VoiceOver.
    @State private var isFast = false
    /// Where the finger is on the scrubber.
    @State private var dragged: Double?
    /// Where an unfinished jump goes. Reading from iCloud can take a while, and the next skip counts from here.
    @State private var target: Double?
    /// Tells a jump from a newer one to the same second.
    @State private var jumps = 0
    @State private var showsControls = true
    /// Each change gives the controls another 3 seconds.
    @State private var uses = 0

    private var isPlaying: Bool { status != .paused }
    private var isAudio: Bool { item.media == .audio }
    private var staysOpen: Bool { !isPlaying || dragged != nil || isAudio || hasVoiceOver || problem != nil }
    private var isWaiting: Bool { problem == nil && (!isReady || status == .waitingToPlayAtSpecifiedRate) }
    private var duration: Double { player.currentItem?.duration.seconds ?? .nan }

    var body: some View {
        ZStack {
            surface
            message.allowsHitTesting(false)
            controls
                .opacity(showsControls || staysOpen ? 1 : 0)
                .allowsHitTesting(showsControls || staysOpen)
                .animation(.easeInOut(duration: 0.2), value: showsControls || staysOpen)
        }
        .foregroundStyle(.white)
        .persistentSystemOverlays(showsControls || staysOpen ? .automatic : .hidden)
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { status = $0 }
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main)) {
            isReady = $0 == .readyToPlay
            if $0 == .failed { showProblem() }
        }
        .onAppear { if player.currentItem == nil { showProblem() } }
        .onChange(of: isHolding || isFast) { _, isFaster in setRate(isFaster ? 2 : speed) }
        .onChange(of: status) {
            uses += 1
            if !isPlaying { isFast = false }
        }
        .onChange(of: staysOpen) {
            showsControls = true
            uses += 1
        }
        .task(id: uses) {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if status == .playing, !staysOpen { showsControls = false }
        }
    }

    private var surface: some View {
        ZStack {
            VideoLayer(player: player)
            HStack(spacing: 0) {
                touchArea(skipping: -30)
                touchArea(skipping: 30)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel(isAudio ? "Recording" : "Video")
        .accessibilityAction(named: isFast ? "Play at chosen speed" : "Play at double speed") { if isPlaying { isFast.toggle() } }
    }

    @ViewBuilder private var message: some View {
        if let problem {
            ContentUnavailableView("Can’t Play This File", systemImage: "play.slash", description: Text(problem))
        } else if isAudio {
            RecordingView(model: model, item: item, player: player)
        }
        if isWaiting { ProgressView().controlSize(.large) }
    }

    /// The hold comes first, so letting go is never a tap. A single tap waits until it can't become a double tap.
    private func touchArea(skipping seconds: Double) -> some View {
        let hold = LongPressGesture().sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isHolding) { value, isHolding, _ in if case .second(true, _) = value { isHolding = true } }
        let doubleTap = TapGesture(count: 2).onEnded { skip(seconds) }
        let tap = TapGesture().onEnded {
            showsControls.toggle()
            uses += 1
        }
        return Color.clear.contentShape(.rect).gesture(hold.exclusively(before: doubleTap.exclusively(before: tap)))
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack {
                if !isAudio { Text(item.name).lineLimit(1).truncationMode(.middle) }
                Spacer()
                if isAudio { SubtitleMenu() }
                FavoriteButton(model: model, item: item)
                Button("Close", systemImage: "xmark") { model.viewing = nil }.keyboardShortcut(.cancelAction)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.linearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
            Spacer()
            VStack(spacing: 0) {
                Scrubber(loaded: LoadedBar(item: item, store: model.store), player: player, duration: duration, target: target, dragged: $dragged, seek: seek)
                HStack(spacing: 16) {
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
                .font(.title3)
                .buttonStyle(ControlStyle())
            }
            .padding(.top, 24)  // where the shade fades out
            .background(.linearGradient(colors: [.clear, .black.opacity(0.6), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func showProblem() { problem = player.currentItem?.error?.localizedDescription ?? "Export it on your Mac to open it in another app." }

    private func playOrPause() {
        if isPlaying {
            player.pause()
            return
        }
        if target ?? player.currentTime().seconds >= duration { player.seek(to: .zero) }
        player.play()
    }

    private func skip(_ seconds: Double) {
        seek(to: skipTarget(from: target ?? player.currentTime().seconds, by: seconds, duration: duration))
    }

    /// A newer jump cancels the one before it, so jumps never pile up.
    private func seek(to seconds: Double) {
        target = seconds
        uses += 1
        jumps += 1
        let mine = jumps
        Task {
            _ = await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
            if mine == jumps { target = nil }
        }
    }

    private func setSpeed(_ new: Float) {
        speed = new
        uses += 1
        isFast = false
        player.defaultRate = new  // used by every later play()
        setRate(new)
    }

    /// Double speed goes only through here and never into `defaultRate`, so a pause ends it too.
    private func setRate(_ rate: Float) {
        if player.timeControlStatus != .paused { player.rate = rate }
    }
}

/// Small symbols that are still easy to hit.
private struct ControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minWidth: 44, minHeight: 44).contentShape(.rect).opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// Redraws with the time, so that the rest of the player doesn't have to.
private struct Scrubber: View {
    let loaded: LoadedBar
    let player: AVPlayer
    let duration: Double
    let target: Double?
    @Binding var dragged: Double?
    let seek: (Double) -> Void
    @State private var now = 0.0
    @State private var observer: Any?

    private var shown: Double { dragged ?? target ?? now }
    private var end: Double { duration.isFinite ? max(duration, 1) : 1 }
    private var total: String { lengthText(duration) }

    var body: some View {
        HStack(spacing: 12) {
            Text(lengthText(shown))
            // Jumps only when the finger lifts, because each jump loads 4 MB pieces from iCloud.
            Slider(value: Binding(get: { min(shown, end) }, set: { if dragged != nil { dragged = $0 } }), in: 0...end) {
                Text("Position")
            } onEditingChanged: { isEditing in
                if !isEditing, let dragged { seek(dragged) }
                dragged = isEditing ? shown : nil
            }
            .background { loaded }  // shows through the empty part of the track
            Text(total)
        }
        .font(.caption)
        .monospacedDigit()
        .disabled(!duration.isFinite)
        .padding(.horizontal)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(lengthText(shown)) of \(total)")
        .accessibilityAdjustableAction { direction in
            guard duration.isFinite else { return }
            seek(skipTarget(from: shown, by: direction == .increment ? duration / 20 : -duration / 20, duration: duration))
        }
        .onChange(of: target) { if target == nil { show(player.currentTime()) } }
        .onAppear {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { time in
                MainActor.assumeIsolated { show(time) }
            }
        }
        .onDisappear {
            if let observer { player.removeTimeObserver(observer) }
            observer = nil
        }
    }

    private func show(_ time: CMTime) { if time.isNumeric { now = time.seconds } }
}

/// Apple's own player view takes the same touches as our gestures.
private struct VideoLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> LayerView { LayerView() }

    func updateUIView(_ view: LayerView, context: Context) { (view.layer as? AVPlayerLayer)?.player = player }

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
}
