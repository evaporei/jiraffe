import AppKit
import JiraffeCore
import SwiftUI

@MainActor
final class AvatarImageCache {
    static let shared = AvatarImageCache()
    private let cache = NSCache<NSURL, NSImage>()

    private init() {
        cache.countLimit = 200
    }

    func image(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func setImage(_ image: NSImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }
}

struct AvatarView: View {
    let assignee: Assignee?
    let size: CGFloat

    @State private var loadedImage: NSImage?

    var body: some View {
        Group {
            if let assignee {
                if let image = loadedImage ?? assignee.avatarURL.flatMap(AvatarImageCache.shared.image(for:)) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                } else {
                    initialsCircle(for: assignee)
                }
            } else {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: size * 0.85))
                    .foregroundStyle(.tertiary)
                    .frame(width: size, height: size)
            }
        }
        .task(id: assignee?.avatarURL) {
            await loadAvatarIfNeeded()
        }
    }

    private func initialsCircle(for assignee: Assignee) -> some View {
        ZStack {
            Circle()
                .fill(avatarColor(for: assignee.displayName))
            Text(assignee.initials)
                .font(.system(size: max(9, size * 0.44), weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }

    private func avatarColor(for name: String) -> Color {
        let palette: [Color] = [.blue, .teal, .indigo, .orange, .pink, .purple, .mint, .cyan]
        let hash = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    private func loadAvatarIfNeeded() async {
        guard let url = assignee?.avatarURL else {
            loadedImage = nil
            return
        }
        if let cached = AvatarImageCache.shared.image(for: url) {
            loadedImage = cached
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let image = NSImage(data: data)
            else {
                return
            }
            AvatarImageCache.shared.setImage(image, for: url)
            loadedImage = image
        } catch {
            // Fall back silently to initials circle.
        }
    }
}
