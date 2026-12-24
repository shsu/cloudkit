@preconcurrency import AVFoundation
import CoreTransferable
import ImageIO
import UniformTypeIdentifiers

nonisolated enum Media { case photo, video, audio }

extension Item {
    private var type: UTType? { UTType(filenameExtension: (name as NSString).pathExtension) }

    /// What the built-in viewer handles. Everything else opens in Quick Look.
    var media: Media? {
        guard !isFolder, let type else { return nil }
        if type.conforms(to: .image), !type.conforms(to: .svg) { return .photo }
        if type.conforms(to: .audio) { return .audio }
        return type.conforms(to: .audiovisualContent) ? .video : nil
    }

    fileprivate var typeIdentifier: String? { type?.identifier }
}

extension MediaInfo {
    @concurrent nonisolated static func read(_ file: URL) async -> MediaInfo? {
        guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .audiovisualContent) else { return nil }
        let asset = AVURLAsset(url: file)
        guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 else { return nil }
        var info = MediaInfo(duration: seconds)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
            let (size, transform, formats) = try? await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        {
            let shown = size.applying(transform)  // swaps the sides of a video filmed upright
            (info.width, info.height) = (Int(abs(shown.width)), Int(abs(shown.height)))
            info.video = formats.first.map { codecName($0.mediaSubType.rawValue) }
        }
        if let track = try? await asset.loadTracks(withMediaType: .audio).first, let formats = try? await track.load(.formatDescriptions) {
            info.audio = formats.first.map { codecName($0.mediaSubType.rawValue) }
        }
        return info
    }
}

/// Made inside the app, because the system thumbnail service can keep its own copies.
enum Thumbnail {
    @concurrent nonisolated static func make(_ file: URL) async -> Data? {
        guard let type = UTType(filenameExtension: file.pathExtension) else { return nil }
        if type.conforms(to: .image) { return image(CGImageSourceCreateWithURL(file as CFURL, nil), size: 640).flatMap(jpeg) }
        guard type.conforms(to: .audiovisualContent), !type.conforms(to: .audio) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        return (try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600))).flatMap { jpeg($0.image) }
    }

    /// Decodes at the size needed, so a 100-megapixel photo can't use up the memory.
    @concurrent nonisolated static func decode(_ data: Data, size: Int) async -> CGImage? {
        image(CGImageSourceCreateWithData(data as CFData, nil), size: size)
    }

    private nonisolated static func image(_ source: CGImageSource?, size: Int) -> CGImage? {
        guard let source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
            ] as CFDictionary)
    }

    private nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }
}

/// Feeds AVPlayer straight from iCloud, so playback starts after the first pieces.
final class MediaStream: NSObject, AVAssetResourceLoaderDelegate {
    /// Nil if the item's ID can't be part of an address. The player then shows an error.
    let asset: AVURLAsset?
    private let item: Item
    private let store: CloudStore
    private let ahead: Int?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(_ item: Item, from store: CloudStore, ahead: Int? = nil) {
        (self.item, self.store, self.ahead) = (item, store, ahead)
        // A made-up scheme is what makes AVPlayer ask the delegate instead of the network.
        asset = URL(string: "cloudvault://\(item.id)").map { AVURLAsset(url: $0) }
        super.init()
        asset?.resourceLoader.setDelegate(self, queue: .main)
    }

    func stop() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        store.stopReadingAhead()
    }

    nonisolated func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        MainActor.assumeIsolated { answer(request) }  // the delegate queue is the main queue
        return true
    }

    nonisolated func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        let id = ObjectIdentifier(request)
        MainActor.assumeIsolated { tasks.removeValue(forKey: id)?.cancel() }
    }

    private func answer(_ request: AVAssetResourceLoadingRequest) {
        if let info = request.contentInformationRequest {
            info.contentType = item.typeIdentifier
            info.contentLength = item.size
            info.isByteRangeAccessSupported = true
        }
        guard let wanted = request.dataRequest else {
            request.finishLoading()
            return
        }
        let length = wanted.requestsAllDataToEndOfResource ? item.size - wanted.requestedOffset : Int64(wanted.requestedLength)
        let id = ObjectIdentifier(request)
        tasks[id] = Task {
            var served = 0
            do {
                for part in try store.pieces(of: item).parts(from: wanted.requestedOffset, length: length) {
                    let data = try await store.piece(part.index, of: item, ahead: ahead)
                    try Task.checkCancellation()
                    wanted.respond(with: data.subdata(in: part.range))
                    // The player holds what it is given in memory. This caps a long request at about 128 Mbps after the first 32 MB.
                    served += 1
                    if served > 8 { try await Task.sleep(for: .milliseconds(250)) }
                }
                request.finishLoading()
            } catch {
                if !Task.isCancelled { request.finishLoading(with: error) }
            }
            if !Task.isCancelled { tasks[id] = nil }
        }
    }
}

/// A photo or video picked from the Photos library. The system removes its file afterwards, so this keeps a copy.
nonisolated struct PickedMedia: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let folder = URL.temporaryDirectory.appending(path: "Vault/\(ImportQueue.pickedFolder)/\(UUID().uuidString)")
            // Fails if the import has ended. Nothing would delete the copy then.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let copy = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMedia(file: copy)
        }
    }
}
