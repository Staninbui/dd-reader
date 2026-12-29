import Foundation

/// Where the preview of a figure, a formula or a reference opens, and how large.
///
/// It leaves free the line with the link and, below it, the line that is read next. Everything is in
/// view coordinates, with the origin at the lower left.
enum ReferencePlacement {
    struct Choice: Equatable {
        var frame: CGRect
        /// Points on screen for one point of the page.
        var scale: CGFloat
    }

    /// Above the content: its name and the buttons.
    static let header: CGFloat = 32
    /// Around the content at the sides and below.
    static let inset: CGFloat = 8
    static let gap: CGFloat = 8
    static let widest: CGFloat = 700
    static let narrowest: CGFloat = 230
    /// Room for a slim scroll bar when the content is taller than the card.
    static let scroller: CGFloat = 12

    /// - Parameters:
    ///   - content: the size on the page.
    ///   - pageScale: how large the page is shown, so that a formula looks the same in both places.
    ///   - shrinks: a picture may become smaller to be seen whole; text stays readable and scrolls.
    ///   - link: the link; `line` is the height of its line.
    ///   - avoiding: what stands over the page already, the most important first.
    static func place(content: CGSize, pageScale: CGFloat, shrinks: Bool, link: CGRect, line: CGFloat,
                      in bounds: CGRect, avoiding: [CGRect] = [], header: CGFloat = Self.header) -> Choice {
        let safe = bounds.insetBy(dx: 8, dy: 8)
        let content = CGSize(width: max(1, content.width), height: max(1, content.height))
        let room = max(1, min(safe.width, widest) - 2 * inset)
        let scale = min(min(max(pageScale, 1), 2), room / content.width)
        let above = max(0, safe.maxY - link.maxY - gap)
        let below = max(0, link.minY - max(line, link.height) * 1.5 - gap - safe.minY)
        let full = content.height * scale + header + inset

        func card(above isAbove: Bool) -> Choice {
            let space = max(min(safe.height, 120), isAbove ? above : below)
            var scale = scale
            if shrinks, full > space { scale = max(min(scale, 0.6), (space - header - inset) / content.height) }
            let wanted = content.height * scale + header + inset
            let height = min(wanted, space).rounded(.down)
            let scrolls = wanted > space + 1
            let width = min(safe.width, max(narrowest, content.width * scale + 2 * inset + (scrolls ? scroller : 0))).rounded(.up)
            let x = min(max(safe.minX, link.midX - width / 2), safe.maxX - width)
            let y = isAbove ? min(link.maxY + gap, safe.maxY - height) : max(safe.minY, link.minY - max(line, link.height) * 1.5 - gap - height)
            return Choice(frame: CGRect(x: x.rounded(.down), y: y.rounded(), width: width, height: height), scale: scale)
        }

        // Above, as long as it is whole there; else below; else where there is more room.
        let first = full <= above ? true : full <= below ? false : above >= below
        var sides = [card(above: first)]
        // The other side only counts when it shows as much.
        let other = card(above: !first)
        if other.frame.height >= min(sides[0].frame.height, 200), other.scale >= sides[0].scale * 0.8 { sides.append(other) }
        for count in stride(from: avoiding.count, through: 1, by: -1) {
            for side in sides {
                if let frame = clear(side.frame, of: Array(avoiding.prefix(count)), in: safe) {
                    return Choice(frame: frame, scale: side.scale)
                }
            }
        }
        return sides[0]
    }

    /// The card where it is, or moved sideways as little as needed to clear everything.
    private static func clear(_ card: CGRect, of obstacles: [CGRect], in safe: CGRect) -> CGRect? {
        let near = obstacles.filter { $0.maxY > card.minY && $0.minY < card.maxY }
        let places = [card.minX] + near.flatMap { [$0.minX - 6 - card.width, $0.maxX + 6] }
        return places.sorted { abs($0 - card.minX) < abs($1 - card.minX) }
            .map { CGRect(x: $0, y: card.minY, width: card.width, height: card.height) }
            .first { card in card.minX >= safe.minX && card.maxX <= safe.maxX && !near.contains { $0.intersects(card) } }
    }

    /// A pinned card keeps its place, but its header always stays within reach.
    static func kept(_ card: CGRect, in bounds: CGRect) -> CGRect {
        let safe = bounds.insetBy(dx: 8, dy: 8)
        var card = card
        card.size.width = min(card.width, max(1, safe.width))
        card.size.height = min(card.height, max(1, safe.height))
        card.origin.x = min(max(safe.minX, card.minX), safe.maxX - card.width)
        card.origin.y = min(max(safe.minY, card.minY), safe.maxY - card.height)
        return card
    }

    /// Where pinned cards stand when the page has this much room, the oldest first. `homes` is where the
    /// reader left them; `scale` is what is left of their size. A card that is too wide becomes smaller as a
    /// whole, and once cards had to move, a newer one never covers the buttons of an older one.
    static func arranged(_ homes: [CGRect], in bounds: CGRect) -> [Choice] {
        arranged(homes, headers: Array(repeating: Self.header, count: homes.count), in: bounds)
    }

    static func arranged(_ homes: [CGRect], headers: [CGFloat], in bounds: CGRect) -> [Choice] {
        let safe = bounds.insetBy(dx: 8, dy: 8)
        func cardHeader(at index: Int) -> CGFloat {
            headers.indices.contains(index) ? headers[index] : Self.header
        }
        var cards = homes.enumerated().map { index, home -> Choice in
            let header = cardHeader(at: index)
            let inner = max(1, home.width - 2 * inset)
            let scale = min(1, max(1, safe.width - 2 * inset) / inner)
            guard scale < 1 else { return Choice(frame: kept(home, in: bounds), scale: 1) }
            let height = ((home.height - header - inset) * scale + header + inset).rounded(.up)
            // The header stays where it was.
            let card = CGRect(x: home.minX, y: home.maxY - height, width: safe.width, height: height)
            return Choice(frame: kept(card, in: bounds), scale: scale)
        }
        guard cards.map(\.frame) != homes else { return cards }
        for index in cards.indices.dropLast().reversed() {
            let header = cardHeader(at: index)
            let card = cards[index].frame
            let above = cards[(index + 1)...].map(\.frame)
            func isClear(_ card: CGRect) -> Bool {
                let top = CGRect(x: card.minX, y: card.maxY - header, width: card.width, height: header)
                return safe.insetBy(dx: -1, dy: -1).contains(card) && !above.contains { $0.intersects(top) }
            }
            let places = [card] + above.flatMap { other in
                [CGRect(x: card.minX, y: other.maxY + 4 + header - card.height, width: card.width, height: card.height),
                 CGRect(x: card.minX, y: other.minY - 4 - card.height, width: card.width, height: card.height),
                 CGRect(x: other.minX - 6 - card.width, y: card.minY, width: card.width, height: card.height),
                 CGRect(x: other.maxX + 6, y: card.minY, width: card.width, height: card.height)]
            }
            guard let place = places.filter(isClear).min(by: {
                hypot($0.minX - card.minX, $0.minY - card.minY) < hypot($1.minX - card.minX, $1.minY - card.minY)
            }) else { return stepped(cards, headers: headers, in: safe) }
            cards[index].frame = place
        }
        return cards
    }

    /// With no room beside each other: each newer card hangs below the header of the one before it.
    private static func stepped(_ cards: [Choice], headers: [CGFloat], in safe: CGRect) -> [Choice] {
        var cards = cards, limit = safe.maxY
        for index in cards.indices {
            let header = headers.indices.contains(index) ? headers[index] : Self.header
            let remaining = ((index + 1)..<cards.count).reduce(CGFloat(0)) { sum, idx in
                sum + (headers.indices.contains(idx) ? headers[idx] : Self.header) + 4
            }
            let card = cards[index].frame
            // Room for the headers still to come, and for something to see in the last one.
            let lowest = min(limit, safe.minY + 120 + remaining)
            let top = max(min(card.maxY, limit), lowest)
            let height = min(card.height, max(header, top - safe.minY))
            cards[index].frame = CGRect(x: card.minX, y: top - height, width: card.width, height: height)
            limit = top - header - 4
        }
        return cards
    }

    /// Whether the pointer is still with the link or its preview: on either, or on the way between them.
    static func holds(_ point: CGPoint, link: CGRect, card: CGRect) -> Bool {
        if link.insetBy(dx: -4, dy: -4).contains(point) || card.insetBy(dx: -6, dy: -6).contains(point) { return true }
        let low = min(link.maxY, card.maxY), high = max(link.minY, card.minY)
        guard low <= high else { return false }
        return point.y >= low - 4 && point.y <= high + 4 && point.x >= link.minX - 24 && point.x <= link.maxX + 24
    }
}
