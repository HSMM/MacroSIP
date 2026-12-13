import SwiftUI
import AppKit
import MacroSIPCore

// Tokens taken from docs/design/mockups.html (macOS mock tokens), expressed with adaptive colours.
extension Color {
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }
}

enum Theme {
    static let fill = Color.primary.opacity(0.06)
    static let fill2 = Color.primary.opacity(0.10)
    static let fill3 = Color.primary.opacity(0.15)
    static let separator = Color.primary.opacity(0.10)
    static let label2 = Color.primary.opacity(0.56)
    static let label3 = Color.primary.opacity(0.30)
    static let blue = Color(nsColor: .controlAccentColor)
    static let blueTint = Color(nsColor: .controlAccentColor).opacity(0.14)
    static let green = Color(nsColor: .systemGreen)
    static let red = Color(nsColor: .systemRed)
    static let orange = Color(nsColor: .systemOrange)
    static let yellow = Color(nsColor: .systemYellow)
    static let control = Color(light: .white, dark: Color(white: 0.23))
    static let controlBorder = Color.primary.opacity(0.14)
    static let segSelected = Color(light: .white, dark: Color(white: 0.36))
    static let content = Color(nsColor: .textBackgroundColor)
    static let groupBackground = Color(light: Color(white: 0.925), dark: Color(white: 0.12))
    static let groupBox = Color(light: .white, dark: Color(white: 0.17))
}

/// Number and avatar helpers shared by the views.
enum Avatar {
    static let palette: [(Color, Color)] = [
        (Color(red: 0.44, green: 0.64, blue: 0.97), Color(red: 0.24, green: 0.45, blue: 0.85)),
        (Color(red: 0.44, green: 0.83, blue: 0.61), Color(red: 0.18, green: 0.64, blue: 0.41)),
        (Color(red: 0.97, green: 0.70, blue: 0.42), Color(red: 0.88, green: 0.48, blue: 0.18)),
        (Color(red: 0.79, green: 0.61, blue: 0.94), Color(red: 0.60, green: 0.38, blue: 0.84)),
        (Color(red: 0.96, green: 0.55, blue: 0.55), Color(red: 0.85, green: 0.33, blue: 0.31)),
        (Color(red: 0.64, green: 0.66, blue: 0.71), Color(red: 0.50, green: 0.53, blue: 0.58)),
    ]

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" }).filter { $0.first?.isLetter == true }
        if words.count >= 2 { return String(words[0].prefix(1) + words[1].prefix(1)).uppercased() }
        if let w = words.first { return String(w.prefix(2)).uppercased() }
        return "#"
    }

    /// Stable colour per name (hash of unicode scalars, not `hashValue`, which changes per launch).
    static func colors(for name: String) -> (Color, Color) {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[sum % palette.count]
    }
}

/// Decoded contact photos by contact id, so a list does not decode its JPEGs on every redraw. An entry
/// is used only while the stored bytes are the ones it was decoded from.
@MainActor
enum PhotoCache {
    private final class Entry {
        let data: Data
        let image: NSImage
        init(data: Data, image: NSImage) { self.data = data; self.image = image }
    }
    private static let cache = NSCache<NSUUID, Entry>()

    static func image(for id: UUID, data: Data) -> NSImage? {
        let key = id as NSUUID
        if let hit = cache.object(forKey: key), hit.data == data { return hit.image }
        guard let image = NSImage(data: data) else { return nil }
        cache.setObject(Entry(data: data, image: image), forKey: key)
        return image
    }
}

/// Circle with the contact's photo, or initials on the colour of the name when there is none.
struct AvatarView: View {
    let name: String
    var size: CGFloat = 32
    var photo: Data?
    var photoID: UUID?

    init(name: String, size: CGFloat = 32, photo: Data? = nil, photoID: UUID? = nil) {
        self.name = name; self.size = size; self.photo = photo; self.photoID = photoID
    }

    init(name: String, size: CGFloat = 32, contact: Contact?) {
        self.init(name: name, size: size, photo: contact?.photo, photoID: contact?.id)
    }

    var body: some View {
        if let photo, let photoID, let image = PhotoCache.image(for: photoID, data: photo) {
            Image(nsImage: image)
                .resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .accessibilityHidden(true)
        } else {
            let (a, b) = Avatar.colors(for: name)
            Text(Avatar.initials(name))
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(LinearGradient(colors: [a, b], startPoint: .top, endPoint: .bottom), in: Circle())
                .accessibilityHidden(true)
        }
    }
}

/// Fallback app icon (the project has no .icns yet): gradient squircle with a handset.
struct AppIconView: View {
    var size: CGFloat = 64
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.17, green: 0.42, blue: 0.93), Color(red: 0.08, green: 0.64, blue: 0.63)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(Image(systemName: "phone.fill").font(.system(size: size * 0.46)).foregroundStyle(.white))
            .shadow(color: .black.opacity(0.18), radius: size * 0.04, y: size * 0.02)
    }
}

enum RegistrationDot {
    case registered, registering, failed, off
}

struct StatusDot: View {
    let kind: RegistrationDot
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch kind {
            case .registered: Circle().fill(Theme.green)
            case .registering: Circle().fill(Theme.orange)
            case .failed: Circle().fill(Theme.red)
            case .off: Circle().strokeBorder(Color.secondary, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
        .breathingPulse(active: kind == .registering, minOpacity: 0.35)
        .animation(Motion.quick(reduceMotion), value: kind)
    }
}

/// Segmented control look from the mockups, with an optional badge on a segment.
/// `.equal` gives every segment the same width. `.byLabel` (the main window's four tabs, SCREENS.md 14 "Tab control")
/// makes each segment as wide as its label and badge plus an equal share of the remaining width, so a long label
/// ("Сообщения") and its badge fit where equal widths would not.
struct SegmentedTabs<Value: Hashable>: View {
    struct Item {
        let value: Value
        let title: String
        var badge: Int = 0
        /// Counts above this show as "<limit>+".
        var badgeLimit: Int?
    }
    enum Widths { case equal, byLabel }
    let items: [Item]
    @Binding var selection: Value
    var height: CGFloat = 24
    var fontSize: CGFloat = 12.5
    var widths: Widths = .equal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillNamespace

    var body: some View {
        Group {
            switch widths {
            case .equal: HStack(spacing: 0) { segments }
            case .byLabel: LabelWidthsLayout { segments }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
        .animation(Motion.quick(reduceMotion), value: selection)
    }

    private var segments: some View {
        let slide = Motion.policy(reduceMotion: reduceMotion).allowsTransformTransitions
        return ForEach(items, id: \.value) { item in
            let selected = item.value == selection
            Button {
                withAnimation(Motion.quick(reduceMotion)) { selection = item.value }
            } label: {
                HStack(spacing: 5) {
                    Text(item.title).font(.system(size: fontSize)).lineLimit(1).minimumScaleFactor(0.85)
                    if item.badge > 0 { CountPill(count: item.badge, limit: item.badgeLimit) }
                }
                .frame(maxWidth: .infinity, minHeight: height - 4)
                .background {
                    if selected {
                        if slide {
                            RoundedRectangle(cornerRadius: 5).fill(Theme.segSelected)
                                .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                                .matchedGeometryEffect(id: "segmentPill", in: pillNamespace)
                        } else {
                            RoundedRectangle(cornerRadius: 5).fill(Theme.segSelected)
                                .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// Each child is as wide as its natural width plus an equal share of what is left of the proposed width. When the natural
/// widths do not fit, they shrink in proportion (the labels then fall back on their minimum scale).
private struct LabelWidthsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: proposal.width ?? natural.reduce(0) { $0 + $1.width }, height: natural.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let natural = subviews.map { $0.sizeThatFits(.unspecified).width }
        let total = natural.reduce(0, +)
        guard !subviews.isEmpty, total > 0 else { return }
        let share = (bounds.width - total) / CGFloat(subviews.count)
        var x = bounds.minX
        for (i, subview) in subviews.enumerated() {
            let width = total <= bounds.width ? natural[i] + share : natural[i] * bounds.width / total
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

struct CountPill: View {
    let count: Int
    /// Counts above this show as "<limit>+".
    var limit: Int?
    var body: some View {
        Text(limit.map { count > $0 ? "\($0)+" : "\(count)" } ?? "\(count)")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 15)
            .background(Capsule().fill(Theme.red))
    }
}

/// Light rounded text-input background with the mockup's focus ring (3 pt tint plus 1 pt accent).
struct FieldBackground: ViewModifier {
    var focused: Bool
    var invalid = false
    var cornerRadius: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(Theme.control))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(invalid ? Theme.red : (focused ? Theme.blue : Theme.controlBorder),
                                  lineWidth: invalid || focused ? 1 : 0.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius + 1.5)
                    .strokeBorder(Theme.blue.opacity(focused ? 0.28 : 0), lineWidth: 3)
                    .padding(-1.5)
            )
            .animation(Motion.quick(reduceMotion), value: focused)
            .animation(Motion.quick(reduceMotion), value: invalid)
    }
}

extension View {
    func fieldBackground(focused: Bool = false, invalid: Bool = false, cornerRadius: CGFloat = 6) -> some View {
        modifier(FieldBackground(focused: focused, invalid: invalid, cornerRadius: cornerRadius))
    }
}

struct IconButton: View {
    let systemName: String
    let help: String
    var size: CGFloat = 13
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: size, weight: .medium))
                .frame(width: 26, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(Theme.label2)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Red round hang-up button used in call rows and summary bar.
struct MiniEndButton: View {
    var size: CGFloat = 22
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "phone.down.fill").font(.system(size: size * 0.5)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Circle().fill(Theme.red))
        }
        .buttonStyle(PressableButtonStyle(emphasis: .prominent))
        .help(help)
        .accessibilityLabel(help)
    }
}

func formatDuration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
}

/// Re-renders every second; the closure computes the text from `Date()`.
struct TickingText: View {
    let text: (Date) -> String
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in Text(text(ctx.date)).monospacedDigit() }
    }
}
