import SwiftUI

nonisolated struct ConversationGeometry: Equatable {
    let offset: CGFloat
    /// The largest offset: the content's height less the height of the visible part.
    let end: CGFloat
    private let isLaidOut: Bool

    init(offset: CGFloat, end: CGFloat, isLaidOut: Bool = true) {
        self.offset = offset
        self.end = end
        self.isLaidOut = isLaidOut
    }

    init(_ geometry: ScrollGeometry) {
        self.init(offset: geometry.contentOffset.y, end: geometry.contentSize.height - geometry.containerSize.height,
                  isLaidOut: geometry.contentSize.height > 0 && geometry.containerSize.height > 0)
    }

    /// Scrolling to the end leaves the padding below the last message hidden. False before the first layout.
    var isAtEnd: Bool { isLaidOut && end - offset < 20 }
}

/// Whether the conversation follows its end while rows and output grow. Not observed, because it changes with every
/// scroll and the conversation must not be drawn again for that.
final class EndFollowing {
    private enum State: Equatable {
        case following
        /// The user scrolled up. from is the end at that time, or nil when the conversation didn't follow its end before.
        case away(from: CGFloat?)
        /// The user opened a row to read it. returns is whether the conversation followed its end before.
        case reading(returns: Bool)
    }

    private var state = State.away(from: nil)
    /// The last offset, or the end when the conversation was past it. 0 when the conversation fits.
    private var position: CGFloat = 0
    /// The offset where following last put the conversation, or where the user opened a row.
    private var mark: CGFloat = 0

    /// Call when a reply, a notice, or an approval scrolls to the end.
    func scrolledToEnd() {
        state = .following
        mark = position
    }

    /// Call before a row opens or closes because the user asked for it.
    func userSetExpanded(_ isExpanded: Bool) {
        if isExpanded {
            if case .reading = state { return }
            state = .reading(returns: state == .following)
            mark = position
        } else if case .reading(let returns) = state {
            state = returns && abs(position - mark) <= 1 ? .following : .away(from: nil)
        }
    }

    /// Returns whether to scroll to the end.
    func update(from old: ConversationGeometry, to new: ConversationGeometry) -> Bool {
        position = min(new.offset, max(0, new.end))
        if new.isAtEnd {
            // The content of an opened row grows in several layouts, and the end can still be in view in the first ones.
            if case .reading = state, new.offset <= mark + 1 { return false }
            state = .following
            mark = position
            return false
        }
        // A new scroll view starts at the top of a conversation read again.
        if new == old { state = .away(from: nil) }
        // A layout can move the conversation up and put it back, which looks as if the user scrolled up.
        if state == .away(from: new.end), abs(new.offset - mark) <= 1 { state = .following }
        guard state == .following else { return false }
        if new.offset < old.offset {
            // Rounding moves the offset up by less than a point, so what counts is the distance from mark.
            if new.end < old.end { mark = new.offset } else if new.offset < mark - 1 { state = .away(from: new.end) }
            return false
        }
        // The content can grow again before scrolling takes effect, so following outlasts isAtEnd.
        mark = max(mark, new.offset)
        return new.end > old.end
    }
}
