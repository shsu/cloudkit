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
                Button("Close", systemImage: "xmark") { model.viewing = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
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

    /// Returns where playback was, or nil if it never began, so that closing early keeps the older position.
    @discardableResult func stop() -> (seconds: Double, duration: Double)? {
        let position = hasBegun ? player.currentItem.map { (player.currentTime().seconds, $0.duration.seconds) } : nil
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
        ZStack { if let playback { controls(playback.player) } }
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

    private func stop(_ playback: Playback) {
        if let last = playback.stop() { model.stopped(item, at: last.seconds, duration: last.duration) }
    }
}

/// Shows how much is ready to play without a connection.
struct LoadedBar: View {
    let item: Item
    let store: CloudStore
    @State private var loaded = 0.0

    var body: some View {
        ProgressView(value: loaded) {
            Text(loaded >= 1 ? "Loaded to the end" : "Loaded to \(loaded.formatted(.percent.precision(.fractionLength(0))))").font(.caption)
                .monospacedDigit()
        }
        .padding([.horizontal, .top])
        .task {
            while !Task.isCancelled {
                loaded = item.size > 0 ? Double(store.loadedEnd(of: item)) / Double(item.size) : 1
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
