import Foundation

/// Where the companion stands when something needs the room she stands in: the lookup card, or the
/// page bar at the bottom. She steps aside as little as needed and goes back when it is free.
enum CompanionPlacement {
    /// Kept between her and what she steps aside for.
    static let gap: CGFloat = 8

    /// One step of her walk from `from` to `to`, or nil when she is as good as there.
    ///
    /// A window stands on whole points, so a part of a point is no step: with two points left in both
    /// directions she once stood still for good, and her balloon stayed where it was.
    static func step(from: CGPoint, to: CGPoint) -> CGPoint? {
        let dx = to.x - from.x, dy = to.y - from.y
        guard max(abs(dx), abs(dy)) >= 3 else { return nil }
        return CGPoint(x: from.x + (dx * 0.35).rounded(.awayFromZero), y: from.y + (dy * 0.35).rounded(.awayFromZero))
    }

    /// How far from her own place she has to stand.
    ///
    /// `parts` are she and, when it is up, her balloon, as they are at her own place. `obstacles`
    /// come most important first: when there is no room to clear them all, the last ones give way.
    /// Her balloon can find a place by itself, so where both do not fit she looks for one alone.
    /// She stays in `area`; only when the first obstacle would stay covered may she leave it, and
    /// then she stays on `screen`. Both count as far as she was there to begin with.
    /// `current` is how far she stands now; she keeps that as long as it is free.
    static func offset(parts: [CGRect], obstacles: [CGRect], area: CGRect, screen: CGRect = .infinite,
                       current: CGVector? = nil) -> CGVector {
        guard let body = parts.first, !obstacles.isEmpty else { return .zero }
        let inside = area.union(body), onScreen = room(screen, for: body)
        let balloons = parts.dropFirst().map { room(screen, for: $0) }
        for count in stride(from: obstacles.count, to: 0, by: -1) {
            let wanted = Array(obstacles.prefix(count))
            if let way = shortestWay(parts, off: wanted, in: [inside] + balloons, current: current) { return way }
            if parts.count > 1, let way = shortestWay([body], off: wanted, in: [inside], current: current) { return way }
        }
        for count in stride(from: obstacles.count, to: 0, by: -1) {
            if let way = shortestWay([body], off: Array(obstacles.prefix(count)), in: [onScreen], current: current) { return way }
        }
        return .zero
    }

    /// What she does when something came, went or moved.
    enum Move: Equatable {
        /// Where she stands is right.
        case stay
        /// Where she stands is free, but there is a better place now. There is no hurry.
        case later(CGVector)
        /// She covers something, or her balloon does and has no other place.
        case now(CGVector)
    }

    /// With the card still up she only walks when that brings her this much nearer to her own place.
    /// A page that was scrolled by a line is no reason.
    static let worthTheWalk: CGFloat = 24

    /// Whether she moves from where she stands, `now` away from her own place. `freer` when something
    /// she stood aside for is gone. Her own place can stay taken, by the page bar in a narrow window,
    /// so she goes back to the nearest place that is free, not only to her own.
    static func move(parts: [CGRect], obstacles: [CGRect], area: CGRect, screen: CGRect = .infinite,
                     now: CGVector, freer: Bool) -> Move {
        guard let body = parts.first else { return .stay }
        guard isClear(parts, of: obstacles, at: now) else {
            return .now(offset(parts: parts, obstacles: obstacles, area: area, screen: screen, current: now))
        }
        let best = offset(parts: parts, obstacles: obstacles, area: area, screen: screen)
        guard best != now else { return .stay }
        let inside = area.union(body)
        func isInside(_ step: CGVector) -> Bool { inside.contains(body.offsetBy(dx: step.dx, dy: step.dy)) }
        let comesIn = !isInside(now) && isInside(best)
        let saved = now.length - best.length
        return best == .zero || comesIn || saved > (freer ? 0.5 : worthTheWalk) ? .later(best) : .stay
    }

    private static func room(_ screen: CGRect, for part: CGRect) -> CGRect { screen == .infinite ? screen : screen.union(part) }

    /// The shortest way off `wanted` for all `parts`, each within its own room.
    private static func shortestWay(_ parts: [CGRect], off wanted: [CGRect], in rooms: [CGRect], current: CGVector?) -> CGVector? {
        func fits(_ step: CGVector) -> Bool {
            zip(parts, rooms).allSatisfy { part, room in room == .infinite || room.contains(part.offsetBy(dx: step.dx, dy: step.dy)) }
        }
        if isClear(parts, of: wanted, at: .zero) { return .zero }
        if let current, isClear(parts, of: wanted, at: current), fits(current) { return current }
        // The nearest free place touches an edge of something on each axis it moves along.
        var across: [CGFloat] = [0], up: [CGFloat] = [0]
        for part in parts {
            for block in wanted {
                across += [block.minX - gap - part.maxX, block.maxX + gap - part.minX]
                up += [block.minY - gap - part.maxY, block.maxY + gap - part.minY]
            }
        }
        let steps: [CGVector] = across.flatMap { dx in up.map { dy in CGVector(dx: dx, dy: dy) } }
        let free = steps.filter { isClear(parts, of: wanted, at: $0) && fits($0) }
        // Of two as near, the higher one, then the one further left: always the same answer.
        return free.min { ($0.length, -$0.dy, $0.dx) < ($1.length, -$1.dy, $1.dx) }
    }

    static func isClear(_ parts: [CGRect], of obstacles: [CGRect], at step: CGVector) -> Bool {
        !parts.contains { part in
            let moved = part.offsetBy(dx: step.dx, dy: step.dy)
            return obstacles.contains { $0.intersects(moved) }
        }
    }
}

private extension CGVector {
    var length: CGFloat { hypot(dx, dy) }
}
