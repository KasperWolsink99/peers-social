import PhotosUI
import SwiftUI
import UIKit

enum PeersTheme {
    static let accent = Color(red: 0.39, green: 0.30, blue: 0.95)
    static let accentSoft = accent.opacity(0.12)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let border = Color.primary.opacity(0.07)
}

struct PeersBackground: View {
    var body: some View {
        ZStack {
            PeersTheme.background
            Circle()
                .fill(PeersTheme.accent.opacity(0.10))
                .frame(width: 280, height: 280)
                .blur(radius: 15)
                .offset(x: 150, y: -330)
        }
        .ignoresSafeArea()
    }
}

struct PeerAvatar: View {
    let name: String
    var size: CGFloat = 44
    var imageData: Data? = nil

    private var initials: String {
        let words = name.split(separator: " ").prefix(2)
        let result = words.compactMap(\.first).map(String.init).joined()
        return result.isEmpty ? "P" : result.uppercased()
    }

    var body: some View {
        Group {
            if let imageData, let image = ImagePolicy.storedImage(imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(initials)
                    .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(
                        colors: [PeersTheme.accent, Color(red: 0.73, green: 0.35, blue: 0.94)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
            }
        }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 2))
            .shadow(color: PeersTheme.accent.opacity(0.22), radius: 8, y: 4)
            .accessibilityLabel("\(name)'s profile")
    }
}

struct ConnectionIntroducersView: View {
    let profiles: [Profile]
    let photoData: [ProfileID: Data]

    private var visibleProfiles: [Profile] { Array(profiles.prefix(2)) }

    private var label: String {
        let names = visibleProfiles.map { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }
        if profiles.count > 2 {
            return "Connected through \(names.joined(separator: ", ")) +\(profiles.count - 2)"
        }
        return "Connected through \(names.joined(separator: " and "))"
    }

    var body: some View {
        if !profiles.isEmpty {
            HStack(spacing: 7) {
                HStack(spacing: -6) {
                    ForEach(visibleProfiles, id: \.id) { profile in
                        PeerAvatar(name: profile.name, size: 22, imageData: photoData[profile.id])
                    }
                }
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        }
    }
}

struct PeersField<Content: View>: View {
    let title: String
    let icon: String
    let content: Content

    init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .tracking(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(PeersTheme.accent)
                    .frame(width: 20)
                content
            }
            .padding(16)
            .background(PeersTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(PeersTheme.border))
        }
    }
}

struct PeersPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(PeersTheme.accent.opacity(configuration.isPressed ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: PeersTheme.accent.opacity(0.24), radius: 12, y: 6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

extension PhotosPickerItem {
    func preparedImage(for frame: ImagePolicy.Frame) async throws -> Data {
        guard let data = try await loadTransferable(type: Data.self) else { throw ImagePolicy.InvalidImage() }
        return try await Task.detached(priority: .userInitiated) {
            try ImagePolicy.prepare(data, frame: frame)
        }.value
    }
}

extension View {
    func textCounter(_ value: String, _ limit: TextLimit) -> some View {
        let count = value.trimmedInput.unicodeScalars.count
        return VStack(alignment: .trailing, spacing: 4) {
            self
            Text("\(count) / \(limit.rawValue)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(count > limit.rawValue ? Color.red : Color.secondary)
        }
    }
}
