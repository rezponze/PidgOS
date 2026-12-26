import AppKit
import SwiftUI

enum ImageCache {
    private static let cache = NSCache<NSURL, NSImage>()

    static func image(_ url: URL) -> NSImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard let i = NSImage(contentsOf: url) else { return nil }
        cache.setObject(i, forKey: url as NSURL)
        return i
    }
}

/// NSImageView wrapper so animated GIFs actually animate.
struct AnimatedImage: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.animates = true
        v.imageScaling = .scaleProportionallyDown
        v.isEditable = false
        for o in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            v.setContentHuggingPriority(.defaultLow, for: o)
            v.setContentCompressionResistancePriority(.defaultLow, for: o)
        }
        return v
    }

    func updateNSView(_ v: NSImageView, context: Context) {
        let img = ImageCache.image(url)
        if v.image !== img { v.image = img }
    }
}

/// Grid of every smiley in the theme, with search. Clicking inserts its shortcut.
struct SmileyPicker: View {
    let theme: SmileyTheme
    var onPick: (String) -> Void
    @State private var query = ""

    private var filtered: [Smiley] {
        let visible = theme.smileys.filter { !$0.hidden }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return visible }
        return visible.filter { s in s.shortcuts.contains { $0.lowercased().contains(q) } || s.file.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                if let icon = theme.iconURL {
                    AnimatedImage(url: icon).frame(width: 20, height: 20)
                }
                Text(theme.title).font(.headline)
                Spacer()
                Text("\(filtered.count) smileys").font(.caption).foregroundStyle(.secondary)
            }
            TextField("Search shortcuts…", text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46, maximum: 60), spacing: 4)], spacing: 4) {
                    ForEach(filtered) { s in
                        Button {
                            onPick(s.shortcuts.first ?? "")
                        } label: {
                            AnimatedImage(url: s.url)
                                .frame(width: 44, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help(s.shortcuts.joined(separator: "  "))
                    }
                }
                .padding(4)
            }
        }
        .padding(10)
        .frame(width: 520, height: 440)
    }
}

/// Strip of autocompletions shown while typing a `:shortcut`.
struct SmileySuggestions: View {
    let matches: [(String, Smiley)]
    var onPick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(matches.enumerated()), id: \.offset) { idx, pair in
                    Button {
                        onPick(pair.0)
                    } label: {
                        HStack(spacing: 4) {
                            AnimatedImage(url: pair.1.url).frame(width: 24, height: 22)
                            Text(pair.0).font(.caption.monospaced())
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(idx == 0 ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 32)
    }
}
