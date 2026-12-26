import Foundation

/// Where the companion stands when something needs the room she stands in: the lookup card, or the
/// page bar at the bottom. She steps aside as little as needed and goes back when it is free.
enum CompanionPlacement {
    /// Kept between her and what she steps aside for.
    static let gap: CGFloat = 8

    /// How far from her own place she has to stand.
    ///
    /// `parts` are she and, when it is up, her balloon, as they are at her own place. `obstacles`
    /// come most important first: when there is no room to clear them all, the last ones give way.
    /// She stays in `area` and her balloon on `screen`, as far as they were there to begin with.
    /// `current` is how far she stands now; she keeps that as long as it is free.
    static func offset(parts: [CGRect], obstacles: [CGRect], area: CGRect, screen: CGRect = .infinite,
                       current: CGVector? = nil) -> CGVector {
        guard let body = parts.first else { return .zero }
        let rooms = [area.union(body)] + parts.dropFirst().map { screen == .infinite ? screen : screen.union($0) }
        func fits(_ step: CGVector) -> Bool {
            zip(parts, rooms).allSatisfy { part, room in room == .infinite || room.contains(part.offsetBy(dx: step.dx, dy: step.dy)) }
        }
        var wanted = obstacles
        while !wanted.isEmpty {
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
            if let best = free.min(by: { ($0.length, -$0.dy, $0.dx) < ($1.length, -$1.dy, $1.dx) }) { return best }
            wanted.removeLast()
        }
        return .zero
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
