import AVKit
import SwiftUI

/// Covers the browser while a photo, video or recording is open.
struct MediaView: View {
    @Bindable var model: VaultModel
    let item: Item

    @AppStorage("sortKey") private var key = SortKey.name
    @AppStorage("sortDescending") private var descending = false

    private var photos: [Item] { model.tree.children(of: item.parent, by: key, descending: descending).filter { $0.media == .photo } }
    /// The iPhone player draws its own Close button.
    private var showsClose: Bool {
        #if os(iOS)
            item.media == .photo
        #else
            true
        #endif
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if item.media == .photo {
                PhotoBrowser(model: model, photos: photos.isEmpty ? [item] : photos, current: item.id)
            } else {
                PlayerView(model: model, item: item)
            }
            if showsClose {
                HStack {
                    if item.media == .audio { SubtitleMenu() }
                    if item.media != .photo { FavoriteButton(model: model, item: item) }
                    Button("Close", systemImage: "xmark") { model.viewing = nil }.keyboardShortcut(.cancelAction)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .padding()
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Exists only while a recording is on screen.
final class Playback {
    let player: AVPlayer
    private let stream: MediaStream
    private var starting: Task<Void, Never>?
    private var hasBegun = false

    init(_ item: Item, from store: CloudStore, ahead: Int? = nil) {
        stream = MediaStream(item, from: store, ahead: ahead)
        player = AVPlayer(playerItem: stream.asset.map { AVPlayerItem(asset: $0) })
    }

    /// Waits until the player knows the duration, because it can't jump to a time before that.
    func begin(at start: @escaping (_ duration: Double) -> Double?) {
        starting = Task {
            while player.currentItem?.status == .unknown {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard let current = player.currentItem, current.status == .readyToPlay else { return }
            if let seconds = start(current.duration.seconds) { _ = await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
            guard !Task.isCancelled else { return }
            hasBegun = true
            player.play()
        }
    }

    /// Nil if playback never began, so that closing early keeps the older position.
    var position: (seconds: Double, duration: Double)? {
        hasBegun ? player.currentItem.map { (player.currentTime().seconds, $0.duration.seconds) } : nil
    }

    /// Returns where playback was.
    @discardableResult func stop() -> (seconds: Double, duration: Double)? {
        let position = self.position
        starting?.cancel()
        hasBegun = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        stream.stop()
        return position
    }
}

/// Starts and stops playback for the player screen of either app, and keeps the position.
struct PlayerHost<Controls: View>: View {
    let model: VaultModel
    let item: Item
    @ViewBuilder let controls: (AVPlayer) -> Controls
    @State private var playback: Playback?

    var body: some View {
        ZStack {
            if let playback {
                controls(playback.player)
                    .onReceive(playback.player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { _ in follow(playback) }
                    .onReceive(playback.player.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main)) { _ in follow(playback) }
                    .task { await saveEveryMinute(playback) }
            }
        }
        .onAppear {
            #if os(iOS)
                try? AVAudioSession.sharedInstance().setCategory(.playback)  // heard even when the phone is on silent
            #endif
            let new = Playback(item, from: model.store)
            playback = new
            model.stopPlayback = { stop(new) }
            new.begin { _ in model.position(of: item) }
        }
        .onDisappear {
            if let playback { stop(playback) }
            playback = nil
            model.stopPlayback = nil
        }
    }

    /// Waiting for data counts as playing. Asks the player itself, because an event can arrive after the player has closed.
    private func follow(_ playback: Playback) {
        model.playing(playback.player.timeControlStatus != .paused && playback.player.currentItem?.status == .readyToPlay)
    }

    /// Playback that waits for data without moving on must not hold off the idle lock forever.
    private func saveEveryMinute(_ playback: Playback) async {
        var last: Double?
        while true {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard let now = playback.position else { continue }
            if now.seconds == last { model.playing(false) } else { follow(playback) }  // it can move again without a new status
            last = now.seconds
            if model.isPlaying { model.stopped(item, at: now.seconds, duration: now.duration) }
        }
    }

    private func stop(_ playback: Playback) {
        if let last = playback.stop() {
            let saving = model.stopped(item, at: last.seconds, duration: last.duration)
            #if os(iOS)
                BackgroundTime.hold(until: saving)
            #else
                _ = saving
            #endif
        }
        model.playing(false)  // after the save, which counts from now if the video was still playing
    }
}

#if os(iOS)
    /// Asks iOS to let the app finish a save, because it can be suspended right after it locks.
    private final class BackgroundTime {
        private var id = UIBackgroundTaskIdentifier.invalid

        static func hold(until work: Task<Void, Never>) {
            let time = BackgroundTime()
            time.id = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { time.end() } }
            Task {
                await work.value
                time.end()
            }
        }

        private func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
#endif

/// How much of the file is ready, as a faint line. It goes away once the rest plays without a connection.
struct LoadedBar: View {
    let item: Item
    let store: CloudStore
    @State private var loaded = 0.0

    var body: some View {
        Capsule().fill(.white.opacity(0.35))
            .frame(height: 3)
            .scaleEffect(x: loaded, anchor: .leading)
            .opacity(loaded < 1 ? 1 : 0)
            .animation(.default, value: loaded)
            .accessibilityElement()
            .accessibilityLabel("Loaded")
            .accessibilityValue(loaded.formatted(.percent.precision(.fractionLength(0))))
            .task {
                while !Task.isCancelled {
                    loaded = item.size > 0 ? min(Double(store.loadedEnd(of: item)) / Double(item.size), 1) : 1
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
    }
}

/// Plays from the middle at double speed without sound.
struct VideoPreview: View {
    let model: VaultModel
    let item: Item
    @State private var playback: Playback?
    @State private var isPlaying = false

    var body: some View {
        ZStack {
            Color.black
            if let data = model.thumbnails[item.id] { DataImage(data: data).scaledToFit() }
            if let playback {
                VideoPlayer(player: playback.player)
                    .opacity(isPlaying ? 1 : 0)
                    .onReceive(playback.player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { if $0 == .playing { isPlaying = true } }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            #if os(iOS)
                try? AVAudioSession.sharedInstance().setCategory(.ambient)  // leaves music from other apps playing
            #endif
            let new = Playback(item, from: model.store, ahead: 4)  // 16 MB, so a resting mouse doesn't download the whole file
            new.player.isMuted = true
            new.player.defaultRate = 2
            new.begin { $0.isFinite ? $0 / 2 : nil }
            playback = new
        }
        .onDisappear {
            playback?.stop()
            playback = nil
        }
    }
}
