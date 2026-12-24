import SwiftUI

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
                FavoriteButton(model: model, item: photos[index])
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
