import AppKit
import Testing
@testable import DDReader

/// WCAG 2.2 contrast checks for the text colors that sit on the app's own surfaces.
/// The real frosted materials under the tints vary with the desktop, so the reading canvas
/// stands in for them; the tints are 80% opaque, which keeps the estimate close.
@Suite(.exclusive)
@MainActor
struct ThemeContrastTests {
    private struct RGB { var r: Double, g: Double, b: Double }

    private func resolve(_ color: NSColor, dark: Bool) throws -> (rgb: RGB, alpha: Double) {
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        let c = try #require(resolved)
        return (RGB(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent)),
                Double(c.alphaComponent))
    }

    private func layer(_ color: NSColor, over base: RGB, dark: Bool) throws -> RGB {
        let top = try resolve(color, dark: dark)
        let a = top.alpha
        return RGB(r: a * top.rgb.r + (1 - a) * base.r,
                   g: a * top.rgb.g + (1 - a) * base.g,
                   b: a * top.rgb.b + (1 - a) * base.b)
    }

    private func luminance(_ c: RGB) -> Double {
        func channel(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    private func ratio(_ a: RGB, _ b: RGB) -> Double {
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Every surface that carries second-level text, composited the way the views stack them.
    private func surfaces(dark: Bool) throws -> [String: RGB] {
        let canvas = try resolve(Theme.canvas, dark: dark).rgb
        let chrome = try resolve(Theme.chrome, dark: dark).rgb
        let sidebar = try layer(Theme.sidebarTint, over: canvas, dark: dark)
        let card = try layer(Theme.cardSurface, over: sidebar, dark: dark)
        let floating = try layer(Theme.floatingTint, over: canvas, dark: dark)
        let floatingInset = try layer(Theme.insetSurface, over: floating, dark: dark)
        let input = try layer(Theme.inputSurface, over: card, dark: dark)
        let welcomeCard = try layer(Theme.cardSurface, over: canvas, dark: dark)
        let hoverRow = try layer(Theme.hoverSurface, over: welcomeCard, dark: dark)
        return ["canvas": canvas, "chrome": chrome, "sidebar": sidebar, "card": card, "floating": floating,
                "floatingInset": floatingInset, "input": input, "hoverRow": hoverRow]
    }

    @Test(arguments: [false, true])
    func secondaryTextMeetsAA(dark: Bool) throws {
        let text = try resolve(Theme.textSecondary, dark: dark).rgb
        for (name, surface) in try surfaces(dark: dark) {
            #expect(ratio(text, surface) >= 4.5, "textSecondary on \(name), dark: \(dark)")
        }
    }

    @Test(arguments: [false, true])
    func secondaryTextStaysBelowPrimary(dark: Bool) throws {
        let card = try #require(try surfaces(dark: dark)["card"])
        let primary = try layer(.labelColor, over: card, dark: dark)
        let secondary = try resolve(Theme.textSecondary, dark: dark).rgb
        #expect(ratio(primary, card) > ratio(secondary, card) * 1.3)
    }

    @Test(arguments: [false, true])
    func whiteOnPrimaryButtonMeetsAA(dark: Bool) throws {
        let fill = try resolve(Theme.accentFill, dark: dark).rgb
        #expect(ratio(RGB(r: 1, g: 1, b: 1), fill) >= 4.5)
    }

    @Test(arguments: [false, true])
    func searchWarningMeetsAA(dark: Bool) throws {
        let pill = try #require(try surfaces(dark: dark)["floatingInset"])
        let warning = try resolve(Theme.statusOrange, dark: dark).rgb
        #expect(ratio(warning, pill) >= 4.5)
    }
}
