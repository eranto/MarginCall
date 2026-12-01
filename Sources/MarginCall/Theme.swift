import SwiftUI
import AppKit

/// "Slate and petrol": cool slate neutrals, hairline borders, one petrol-teal accent.
/// Interface text is set in Avenir Next (ships with macOS); the editor keeps the system monospace.
enum Theme {
    private static func dyn(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
    private static func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    // Interface font
    static let fontFamily = "Avenir Next"
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Font.custom(fontFamily, fixedSize: size).weight(weight)
    }
    static func nsFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "AvenirNext-Regular", size: size) ?? NSFont.systemFont(ofSize: size)
    }

    static let nsBackground = dyn(rgb(0xFFFFFF), rgb(0x16181B))
    static let nsSidebar = dyn(rgb(0xF3F5F7), rgb(0x1D2024))
    static let nsCanvas = dyn(rgb(0xE9EDF0), rgb(0x101214))
    static let nsText = dyn(rgb(0x222930), rgb(0xE4E7EA))
    static let nsSecondary = dyn(rgb(0x65707B), rgb(0x98A1AB))
    static let nsTertiary = dyn(rgb(0x222930, 0.36), rgb(0xFFFFFF, 0.30))
    static let nsBorder = dyn(rgb(0x222930, 0.11), rgb(0xFFFFFF, 0.10))
    static let nsHover = dyn(rgb(0x222930, 0.06), rgb(0xFFFFFF, 0.06))
    static let nsSelected = dyn(rgb(0x222930, 0.10), rgb(0xFFFFFF, 0.11))
    static let nsAccent = dyn(rgb(0x0C7A89), rgb(0x3DB4C4))
    static let nsCallout = dyn(rgb(0xFFF0BF), rgb(0x3D3418))
    static let nsTodo = dyn(rgb(0xFFD64A), rgb(0x86660A))
    static let nsFlash = dyn(rgb(0xD2EDF1), rgb(0x17424B))
    // Changes awaiting review
    static let nsAdded = dyn(rgb(0xDFF3E3), rgb(0x1B3A26))
    static let nsAddedBar = dyn(rgb(0x2E9E5B), rgb(0x4CC27F))
    static let nsRemoved = dyn(rgb(0xFBE3E3), rgb(0x452222))

    // Syntax colours
    static let nsCommand = dyn(rgb(0x3F4FB0), rgb(0x8F9CEB))
    static let nsArgument = dyn(rgb(0x1A7A5A), rgb(0x5FC49E))
    static let nsMath = dyn(rgb(0xA3327B), rgb(0xE07FBB))
    static let nsEnvironment = dyn(rgb(0xAD5C08), rgb(0xE3A455))
    static let nsComment = dyn(rgb(0x8A9199), rgb(0x6B7279))
    static let nsRed = dyn(rgb(0xCF3A3A), rgb(0xFF7B72))
    static let nsOrange = dyn(rgb(0xC46810), rgb(0xF0A04B))

    static let background = Color(nsColor: nsBackground)
    static let sidebar = Color(nsColor: nsSidebar)
    static let canvas = Color(nsColor: nsCanvas)
    static let text = Color(nsColor: nsText)
    static let secondary = Color(nsColor: nsSecondary)
    static let tertiary = Color(nsColor: nsTertiary)
    static let border = Color(nsColor: nsBorder)
    static let hover = Color(nsColor: nsHover)
    static let selected = Color(nsColor: nsSelected)
    static let accent = Color(nsColor: nsAccent)
    static let callout = Color(nsColor: nsCallout)
    static let red = Color(nsColor: nsRed)
    static let orange = Color(nsColor: nsOrange)
    static let added = Color(nsColor: nsAdded)
    static let addedBar = Color(nsColor: nsAddedBar)
    static let removed = Color(nsColor: nsRemoved)
}

/// Borderless button that shows a soft grey pill on hover.
struct GhostButtonStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        GhostBody(configuration: configuration, active: active)
    }
    private struct GhostBody: View {
        let configuration: ButtonStyleConfiguration
        let active: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(Theme.font(12.5, .medium))
                .foregroundStyle(enabled ? Theme.secondary : Theme.tertiary)
                .padding(.horizontal, 7).frame(height: 26)
                .background(configuration.isPressed ? Theme.selected : (hovering || active ? Theme.hover : Color.clear),
                            in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Row container with a hover and selection background.
struct HoverRow<Content: View>: View {
    var selected = false
    @ViewBuilder var content: () -> Content
    @State private var hovering = false
    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.selected : (hovering ? Theme.hover : Color.clear), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
