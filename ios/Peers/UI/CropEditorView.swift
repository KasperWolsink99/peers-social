import SwiftUI
import UIKit

struct PendingCrop: Identifiable {
    let id = UUID()
    let data: Data
    let preview: ImagePolicy.Preview
    let frame: ImagePolicy.Frame

    init(data: Data, preview: ImagePolicy.Preview, frame: ImagePolicy.Frame = .profile) {
        self.data = data
        self.preview = preview
        self.frame = frame
    }
}

// Gestures update the selection without invalidating the SwiftUI view during layout.
private final class CropSelection {
    var crop: ImagePolicy.Crop
    init(_ crop: ImagePolicy.Crop) { self.crop = crop }
}

struct CropEditorView: View {
    let data: Data
    let preview: ImagePolicy.Preview
    let frame: ImagePolicy.Frame
    let title: String
    let onSkip: (() -> Void)?
    let onCancel: () -> Void
    let onPrepared: (Data) -> Void

    @State private var selection: CropSelection
    @State private var resetToken = 0
    @State private var isPreparing = false
    @State private var errorMessage: String?

    init(data: Data, preview: ImagePolicy.Preview, frame: ImagePolicy.Frame, title: String,
         onSkip: (() -> Void)? = nil, onCancel: @escaping () -> Void, onPrepared: @escaping (Data) -> Void) {
        self.data = data
        self.preview = preview
        self.frame = frame
        self.title = title
        self.onSkip = onSkip
        self.onCancel = onCancel
        self.onPrepared = onPrepared
        _selection = State(initialValue: CropSelection(ImagePolicy.defaultCrop(sourceSize: preview.sourceSize, frame: frame)))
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
                    CropScrollRepresentable(image: preview, selection: selection, resetToken: resetToken)
                        .frame(width: width, height: height)
                        .overlay(CropGridOverlay())
                        .clipShape(Rectangle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                HStack(spacing: 16) {
                    Text("Pinch to zoom and drag to reposition")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                    if let onSkip {
                        Button("Skip picture", action: onSkip)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .disabled(isPreparing)
                    }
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
        let crop = selection.crop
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
    let image: ImagePolicy.Preview
    let selection: CropSelection
    let resetToken: Int

    func makeUIView(context: Context) -> CropScrollContainer {
        CropScrollContainer(image: image, selection: selection, resetToken: resetToken)
    }

    func updateUIView(_ view: CropScrollContainer, context: Context) {
        if view.resetToken != resetToken {
            view.resetToken = resetToken
            view.resetCrop()
        }
    }
}

private final class CropScrollContainer: UIScrollView, UIScrollViewDelegate {
    let imageView: UIImageView
    let selection: CropSelection
    var resetToken: Int

    private var configuredSize = CGSize.zero
    private let sourceSize: CGSize
    private var configuring = false

    init(image: ImagePolicy.Preview, selection: CropSelection, resetToken: Int) {
        self.selection = selection
        self.resetToken = resetToken
        sourceSize = image.sourceSize
        imageView = UIImageView(image: image.image)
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
        guard !configuring, bounds.width > 0, bounds.height > 0,
              configuredSize != bounds.size else { return }
        configuredSize = bounds.size
        configure(selection.crop)
    }

    func resetCrop() {
        guard configuredSize != .zero else { return }
        configure(nil)
    }

    private func configure(_ saved: ImagePolicy.Crop?) {
        configuring = true
        let fill = max(bounds.width / sourceSize.width, bounds.height / sourceSize.height)
        minimumZoomScale = min(1, fill)
        maximumZoomScale = max(1, fill * 5)
        zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: sourceSize)
        contentSize = sourceSize
        minimumZoomScale = fill
        maximumZoomScale = fill * 5
        let desired = saved.map { bounds.width / ($0.width * sourceSize.width) } ?? fill
        zoomScale = min(max(desired, fill), maximumZoomScale)
        let scaled = CGSize(width: sourceSize.width * zoomScale, height: sourceSize.height * zoomScale)
        contentSize = scaled
        let x = saved.map { $0.left * scaled.width } ?? (scaled.width - bounds.width) / 2
        let y = saved.map { $0.top * scaled.height } ?? (scaled.height - bounds.height) / 2
        setContentOffset(CGPoint(x: max(0, min(x, scaled.width - bounds.width)),
                                 y: max(0, min(y, scaled.height - bounds.height))), animated: false)
        configuring = false
        notifyCrop()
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
        guard !configuring, configuredSize == bounds.size, bounds.width > 0,
              bounds.height > 0, zoomScale >= minimumZoomScale else { return }
        let size = sourceSize
        let rawWidth = bounds.width / zoomScale / size.width
        let rawHeight = bounds.height / zoomScale / size.height
        let width = min(max(rawWidth, 0), 1)
        let height = min(max(rawHeight, 0), 1)
        let left = min(max(contentOffset.x / zoomScale / size.width, 0), max(0, 1 - width))
        let top = min(max(contentOffset.y / zoomScale / size.height, 0), max(0, 1 - height))
        let crop = ImagePolicy.Crop(left: left, top: top, width: width, height: height)
        selection.crop = crop
    }
}
