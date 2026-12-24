import SwiftUI
import UIKit

struct PendingCrop: Identifiable {
    let id = UUID()
    let data: Data
    let preview: UIImage
    let frame: ImagePolicy.Frame

    init(data: Data, preview: UIImage, frame: ImagePolicy.Frame = .profile) {
        self.data = data
        self.preview = preview
        self.frame = frame
    }
}

struct CropEditorView: View {
    let data: Data
    let preview: UIImage
    let frame: ImagePolicy.Frame
    let title: String
    let onCancel: () -> Void
    let onPrepared: (Data) -> Void

    @State private var crop: ImagePolicy.Crop
    @State private var resetToken = 0
    @State private var isPreparing = false
    @State private var errorMessage: String?

    init(data: Data, preview: UIImage, frame: ImagePolicy.Frame, title: String,
         onCancel: @escaping () -> Void, onPrepared: @escaping (Data) -> Void) {
        self.data = data
        self.preview = preview
        self.frame = frame
        self.title = title
        self.onCancel = onCancel
        self.onPrepared = onPrepared
        _crop = State(initialValue: ImagePolicy.defaultCrop(sourceSize: preview.size, frame: frame))
    }

    var body: some View {
        NavigationStack {
            editorContent
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.black, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar { editorToolbar }
        }
        .tint(PeersTheme.accent)
    }

    private var editorContent: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 16) {
                GeometryReader { geometry in
                    let ratio = frame.aspectRatio
                    let maxWidth = max(1, geometry.size.width - 32)
                    let maxHeight = max(1, geometry.size.height - 8)
                    let width = min(maxWidth, maxHeight * ratio)
                    let height = width / ratio
                    CropScrollRepresentable(image: preview, crop: $crop, resetToken: resetToken)
                        .frame(width: width, height: height)
                        .overlay(CropGridOverlay())
                        .clipShape(Rectangle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                HStack(spacing: 16) {
                    Text("Pinch to zoom and drag to reposition")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                    Button("Reset") { resetToken += 1 }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .disabled(isPreparing)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.vertical, 12)

            if isPreparing {
                Color.black.opacity(0.55).ignoresSafeArea()
                ProgressView("Preparing…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .padding(20)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { onCancel() }
                .disabled(isPreparing)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { finish() }
                .fontWeight(.bold)
                .disabled(isPreparing)
        }
    }

    private func finish() {
        isPreparing = true
        errorMessage = nil
        let data = data
        let frame = frame
        let crop = crop
        Task { @MainActor in
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try ImagePolicy.prepare(data, frame: frame, crop: crop)
                }.value
                isPreparing = false
                onPrepared(prepared)
            } catch {
                errorMessage = error.localizedDescription
                isPreparing = false
            }
        }
    }
}

private struct CropGridOverlay: View {
    var body: some View {
        GeometryReader { geometry in
            Path { path in
                let width = geometry.size.width
                let height = geometry.size.height
                for index in 1...2 {
                    let x = width * CGFloat(index) / 3
                    let y = height * CGFloat(index) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: height))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: width, y: y))
                }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 1)
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

private struct CropScrollRepresentable: UIViewRepresentable {
    let image: UIImage
    @Binding var crop: ImagePolicy.Crop
    let resetToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(crop: $crop)
    }

    func makeUIView(context: Context) -> CropScrollContainer {
        let view = CropScrollContainer(image: image)
        view.onCropChanged = { [weak coordinator = context.coordinator] newCrop in
            coordinator?.update(newCrop)
        }
        context.coordinator.lastResetToken = resetToken
        return view
    }

    func updateUIView(_ view: CropScrollContainer, context: Context) {
        if context.coordinator.lastResetToken != resetToken {
            context.coordinator.lastResetToken = resetToken
            view.resetCrop()
        }
    }

    final class Coordinator {
        private let crop: Binding<ImagePolicy.Crop>
        var lastResetToken = 0

        init(crop: Binding<ImagePolicy.Crop>) {
            self.crop = crop
        }

        func update(_ newCrop: ImagePolicy.Crop) {
            if crop.wrappedValue != newCrop {
                crop.wrappedValue = newCrop
            }
        }
    }
}

private final class CropScrollContainer: UIScrollView, UIScrollViewDelegate {
    let imageView: UIImageView
    var onCropChanged: ((ImagePolicy.Crop) -> Void)?

    private var configuredSize = CGSize.zero
    private var didConfigure = false

    init(image: UIImage) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bounces = true
        bouncesZoom = true
        decelerationRate = .fast
        backgroundColor = .black
        addSubview(imageView)
        imageView.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0,
              let image = imageView.image,
              image.size.width > 0, image.size.height > 0 else { return }
        guard !didConfigure || configuredSize != bounds.size else { return }
        configuredSize = bounds.size
        let fill = max(bounds.width / image.size.width, bounds.height / image.size.height)
        minimumZoomScale = fill
        maximumZoomScale = fill * 5
        imageView.frame = CGRect(origin: .zero, size: image.size)
        didConfigure = true
        zoomScale = fill
        centerContent()
        notifyCrop()
    }

    func resetCrop() {
        guard didConfigure else { return }
        zoomScale = minimumZoomScale
        centerContent()
        notifyCrop()
    }

    private func centerContent() {
        guard let image = imageView.image else { return }
        let scaled = CGSize(width: image.size.width * zoomScale, height: image.size.height * zoomScale)
        contentSize = scaled
        let offsetX = max(0, (scaled.width - bounds.width) / 2)
        let offsetY = max(0, (scaled.height - bounds.height) / 2)
        setContentOffset(CGPoint(x: offsetX, y: offsetY), animated: false)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        notifyCrop()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        notifyCrop()
    }

    private func notifyCrop() {
        guard didConfigure, let image = imageView.image, zoomScale > 0,
              bounds.width > 0, bounds.height > 0,
              image.size.width > 0, image.size.height > 0 else { return }
        let size = image.size
        let rawWidth = bounds.width / zoomScale / size.width
        let rawHeight = bounds.height / zoomScale / size.height
        let width = min(max(rawWidth, 0), 1)
        let height = min(max(rawHeight, 0), 1)
        let left = min(max(contentOffset.x / zoomScale / size.width, 0), max(0, 1 - width))
        let top = min(max(contentOffset.y / zoomScale / size.height, 0), max(0, 1 - height))
        onCropChanged?(ImagePolicy.Crop(left: left, top: top, width: width, height: height))
    }
}
