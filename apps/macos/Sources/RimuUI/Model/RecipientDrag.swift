import CoreGraphics

/// Recipients being dragged from one address field to another. Points and
/// frames are in the window, from its top left corner.
struct RecipientDrag: Equatable {
    /// The recipients carried, with the field they come from.
    let carried: RecipientSelection
    /// The chips carried, the one under the pointer first.
    let chips: [RecipientChip]
    /// How far the pointer is from that chip's top left corner.
    let grab: CGSize
    /// Where the pointer is.
    var point: CGPoint
    /// The place they would drop now, if any.
    var hit: RecipientZones.Hit?

    /// The field they would drop in now, if any.
    var target: AddressField? {
        hit?.field
    }
}

/// Where dragged recipients can be dropped: the rows of the full editor, or
/// the labels, chips and slots of the quick reply's one row. The views on
/// screen report their frames.
@MainActor
final class RecipientZones {
    /// A part of the window that belongs to an address field.
    enum Zone: Hashable {
        /// A row of the full editor.
        case row(AddressField)
        /// A label in the quick reply.
        case label(AddressField)
        /// A recipient in the quick reply, by its position.
        case chip(AddressField, Int)
        /// The place at the end of a field in the quick reply.
        case slot(AddressField)

        /// The field it belongs to.
        var field: AddressField {
            switch self {
            case .row(let field), .label(let field), .chip(let field, _), .slot(let field):
                return field
            }
        }

        /// How far around it a drop still counts.
        fileprivate var reach: CGSize {
            switch self {
            // To the window's edges; the next row begins right under it.
            case .row: return CGSize(width: 20, height: 0)
            // Half of the gap between two items.
            case .label, .chip, .slot: return CGSize(width: 4, height: 3)
            }
        }
    }

    /// The field under the pointer, with the frame of what is there.
    struct Hit: Equatable {
        /// The field.
        let field: AddressField
        /// The frame the pointer went into.
        let frame: CGRect
    }

    /// The frames, by zone.
    private var frames: [Zone: CGRect] = [:]

    /// Take note of a zone's frame.
    ///
    /// - Parameters:
    ///   - frame: The frame; `nil` once it is off the screen.
    ///   - zone: The zone.
    func set(_ frame: CGRect?, for zone: Zone) {
        frames[zone] = frame
    }

    /// Where a zone is.
    ///
    /// - Parameter zone: The zone.
    /// - Returns: Its frame, while it is on the screen.
    func frame(of zone: Zone) -> CGRect? {
        frames[zone]
    }

    /// The field under the pointer.
    ///
    /// - Parameters:
    ///   - point: The pointer.
    ///   - source: The field the recipients come from, which is no target.
    ///   - held: The target so far. A slot grows when it becomes the target
    ///     and may then wrap onto the next line; it stays the target while
    ///     the pointer is where it was.
    /// - Returns: The target, or `nil` over anything else.
    func hit(at point: CGPoint, from source: AddressField, holding held: Hit?) -> Hit? {
        let found: (Zone, CGRect)? = frames.first { zone, frame in
            zone.field != source && frame.insetBy(dx: -zone.reach.width, dy: -zone.reach.height).contains(point)
        }
        if let (zone, frame) = found {
            return zone.field == held?.field ? held : Hit(field: zone.field, frame: frame)
        }
        return held.flatMap { $0.frame.contains(point) ? $0 : nil }
    }
}
