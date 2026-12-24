import AVKit
import SwiftUI

/// Covers the browser while a photo, video or recording is open.
struct MediaView: View {
    @Bindable var model: VaultModel
    let item: Item

    private var photos: [Item] { model.tree.children(of: item.parent).filter { $0.media == .photo } }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if item.media == .photo {
                PhotoBrowser(model: model, photos: photos.isEmpty ? [item] : photos, current: item.id)
            } else {
                PlayerView(model: model, item: item)
            }
            Button("Close", systemImage: "xmark") { model.viewing = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .padding()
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

struct PlayerView: View {
    let model: VaultModel
    let item: Item
    @State private var playback: Playback?

    var body: some View {
        ZStack { if let playback { PlayerControls(item: item, player: playback.player, store: model.store) } }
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

private struct PlayerControls: View {
    let item: Item
    let player: AVPlayer
    let store: CloudStore
    private static let speeds: [Float] = [1, 1.25, 1.5]
    @State private var loaded = 0.0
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

    private func showProblem() { problem = player.currentItem?.error?.localizedDescription ?? "Export it to open it in another app." }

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

struct PhotoBrowser: View {
    let model: VaultModel
    let photos: [Item]
    @State var current: String?
    @State private var isZoomed = false

    private var index: Int { photos.firstIndex { $0.id == current } ?? 0 }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(photos) { photo in
                    PhotoPage(model: model, photo: photo, isCurrent: photo.id == current, isZoomed: $isZoomed)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .scrollDisabled(isZoomed)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 24) {
                Button("Previous", systemImage: "chevron.left") { move(-1) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
                Text("\(index + 1) of \(photos.count)").monospacedDigit()
                Button("Next", systemImage: "chevron.right") { move(1) }.keyboardShortcut(.rightArrow, modifiers: []).disabled(index == photos.count - 1)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding()
        }
    }

    private func move(_ step: Int) {
        guard photos.indices.contains(index + step) else { return }
        isZoomed = false
        withAnimation { current = photos[index + step].id }
    }
}

private struct PhotoPage: View {
    let model: VaultModel
    let photo: Item
    let isCurrent: Bool
    @Binding var isZoomed: Bool
    @State private var image: CGImage?
    @State private var problem: String?
    @State private var scale = 1.0
    @State private var offset = CGSize.zero
    @GestureState private var pinch = 1.0
    @GestureState private var drag = CGSize.zero

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if let small = model.thumbnails[photo.id] {
                DataImage(data: small).scaledToFit()
            }
            if let problem { Text(problem).foregroundStyle(.white) } else if image == nil { ProgressView().tint(.white) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(scale * pinch)
        .offset(x: offset.width + drag.width, y: offset.height + drag.height)
        .contentShape(.rect)
        .onTapGesture(count: 2) { withAnimation { zoom(to: scale > 1 ? 1 : 2.5) } }
        .gesture(
            MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in withAnimation { zoom(to: scale * value.magnification) } }
        )
        .simultaneousGesture(
            DragGesture()
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in offset = CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height) },
            isEnabled: scale > 1
        )
        .clipped()
        .accessibilityLabel(photo.name)
        .onChange(of: isCurrent) { zoom(to: 1) }
        .task {
            do {
                let pieces = try model.store.pieces(of: photo)
                var data = Data()
                for index in 0..<pieces.count {
                    try Task.checkCancellation()
                    data.append(try await model.store.piece(index, of: photo))
                }
                image = await Thumbnail.decode(data, size: 4096)
                if image == nil { problem = "This photo can’t be shown." }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
        .onDisappear { image = nil }
    }

    private func zoom(to new: Double) {
        scale = min(max(new, 1), 6)
        if scale == 1 { offset = .zero }
        if isCurrent { isZoomed = scale > 1 }
    }
}

struct DataImage: View {
    let data: Data

    var body: some View {
        #if os(iOS)
            if let image = UIImage(data: data) { Image(uiImage: image).resizable() }
        #else
            if let image = NSImage(data: data) { Image(nsImage: image).resizable() }
        #endif
    }
}

@available(*, deprecated, message: "probe deprecated call")
func probeDeprecated() -> Int { 1 }

func probeDeprecatedCaller() -> Int { probeDeprecated() }
