import AppKit
import CoreImage
import PDFKit

/// Whether the pages are shown dark. The light and the dark look of the app each remember their own
/// choice, so a Mac that turns dark in the evening takes the pages with it once that was picked.
@MainActor
final class NightPages {
    static let shared = NightPages(defaults: .standard)

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private static func key(_ appearance: NSAppearance) -> String {
        Theme.isDark(appearance) ? "DDReader.nightPages.dark" : "DDReader.nightPages.light"
    }

    /// Off until the reader asks for it: an update must not change how anyone's papers look.
    func isOn(in appearance: NSAppearance) -> Bool { defaults.bool(forKey: Self.key(appearance)) }

    func setOn(_ on: Bool, in appearance: NSAppearance) { defaults.set(on, forKey: Self.key(appearance)) }
}

/// What dimming does to a color: white paper turns dark, black ink turns light, and a hue stays the
/// hue it was, so a red curve is still the red one in the legend. Photographs come out with light and
/// dark swapped, which is why the way back to white is one press.
///
/// It works on the view alone. The document in memory and every file written know nothing of it.
enum PageLight {
    /// White paper and black ink as they are shown, and the canvas around the page. sRGB.
    static let paper = components(0x1B1C1F)
    static let ink = components(0xDCDBD8)
    static let surround = components(0x2A2B2F)

    /// Set by the page view; marks are drawn for the page they lie on.
    @MainActor static var marksAreDimmed = false

    /// The canvas is filtered with the page, so it gets the color that comes out as `surround`.
    static let canvas = color(before(surround))

    // MARK: Formula

    /// Close to how evenly steps of gray are seen.
    private static let gamma = 2.2
    private static let weights = SIMD3<Double>(0.2126, 0.7152, 0.0722)
    /// Every color moves along the gray axis by its own lightness: black up to `lift`, white down to the paper.
    private static let lift = encoded(ink)
    private static let fall: SIMD3<Double> = {
        let depth: SIMD3<Double> = lift - encoded(paper)
        return SIMD3(depth.x + 1, depth.y + 1, depth.z + 1)
    }()

    private static func lightness(_ c: SIMD3<Double>) -> Double {
        c.x * weights.x + c.y * weights.y + c.z * weights.z
    }

    static func dimmed(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let seen: SIMD3<Double> = encoded(color)
        let drop: SIMD3<Double> = fall * lightness(seen)
        return decoded(seen + lift - drop)
    }

    /// The color that `dimmed` turns into `shown`.
    static func before(_ shown: SIMD3<Double>) -> SIMD3<Double> {
        let left: SIMD3<Double> = encoded(shown) - lift
        let share: Double = lightness(left) / (1 - lightness(fall))
        let drop: SIMD3<Double> = fall * share
        return decoded(left + drop)
    }

    /// The same as `dimmed`, for Core Animation, which hands filters linear values.
    static func filters() -> [CIFilter] {
        func row(_ index: Int) -> CIVector {
            var row: SIMD3<Double> = weights * (-fall[index])
            row[index] += 1
            return CIVector(x: row.x, y: row.y, z: row.z, w: 0)
        }
        return [
            CIFilter(name: "CIGammaAdjust", parameters: ["inputPower": 1 / gamma]),
            CIFilter(name: "CIColorMatrix", parameters: [
                "inputRVector": row(0), "inputGVector": row(1), "inputBVector": row(2),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: lift.x, y: lift.y, z: lift.z, w: 0)
            ]),
            CIFilter(name: "CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
            ]),
            CIFilter(name: "CIGammaAdjust", parameters: ["inputPower": gamma])
        ].compactMap { $0 }
    }

    // MARK: Colors

    static func color(_ c: SIMD3<Double>) -> NSColor {
        NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }

    private static func components(_ hex: UInt32) -> SIMD3<Double> {
        func part(_ shift: UInt32) -> Double { Double((hex >> shift) & 0xFF) / 255 }
        return SIMD3(part(16), part(8), part(0))
    }

    private static func encoded(_ c: SIMD3<Double>) -> SIMD3<Double> {
        each(c) { v in
            let linear: Double = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            return pow(linear, 1 / gamma)
        }
    }

    private static func decoded(_ c: SIMD3<Double>) -> SIMD3<Double> {
        each(c) { v in
            let linear: Double = pow(min(1, max(0, v)), gamma)
            if linear <= 0.0031308 { return linear * 12.92 }
            return 1.055 * pow(linear, 1 / 2.4) - 0.055
        }
    }

    private static func each(_ c: SIMD3<Double>, _ change: (Double) -> Double) -> SIMD3<Double> {
        SIMD3(change(c.x), change(c.y), change(c.z))
    }
}

extension ReadingView {
    /// The pages, their marks and the canvas. Notices, the search bar and the box typed into on a
    /// form lie on this view itself, above it.
    private var pageScroller: NSScrollView? {
        documentView?.enclosingScrollView ?? subviews.lazy.compactMap { $0 as? NSScrollView }.first
    }

    /// Shows the pages as they were chosen for the app's present look. True when that changed.
    @discardableResult
    func updatePageLight() -> Bool {
        let dim = nightPages.isOn(in: effectiveAppearance), changed = dim != isDimmed
        isDimmed = dim
        PageLight.marksAreDimmed = dim
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.backgroundColor = dim ? PageLight.canvas : Theme.canvas
        }
        // The shadow around a page would come out as a bright rim.
        if pageShadowsEnabled == dim { pageShadowsEnabled = !dim }
        if let scroller = pageScroller {
            // Left alone until the reader first dims a page.
            if dim, scroller.contentFilters.isEmpty {
                undimmedAppearance = scroller.appearance
                scroller.wantsLayer = true
                scroller.contentFilters = PageLight.filters()
                // Selections and scroll bars in the colors for a white page, which then turn dark with it.
                scroller.appearance = NSAppearance(named: .aqua)
            } else if !dim, !scroller.contentFilters.isEmpty {
                scroller.contentFilters = []
                scroller.appearance = undimmedAppearance
            }
        }
        if changed { onPageLight?() }
        return changed
    }

    /// The same with a book open: its marks are drawn already and have to follow.
    func repaintPages() {
        let changed = updatePageLight()
        guard let document else { return }
        HighlightRenderer.retint(document, for: effectiveAppearance)
        if changed {
            reader?.drawPageItems()
            reader?.formEditor?.matchPage()
            reader?.search.pageLightChanged()
            reader?.wordMarks.pageLightChanged()
            reader?.laterMarks.pageLightChanged()
        }
        visiblePages.forEach { annotationsChanged(on: $0) }
    }

    func toggleNightPages() {
        nightPages.setOn(!isDimmed, in: effectiveAppearance)
        repaintPages()
        if isDimmed { showNotice(tr("页面变暗了，看照片时可以按 ⇧⌘M 换回白纸")) }
    }
}
