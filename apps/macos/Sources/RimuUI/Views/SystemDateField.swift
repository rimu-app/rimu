import AppKit
import SwiftUI

/// The system's date or time field (`NSDatePicker`, text field style)
/// with no bezel and no background of its own, so that it sits in a box
/// drawn by the app: the fields of "Pick Date and Time" (Figma
/// 496:60134). The Mac's settings decide the order and form of the parts.
struct SystemDateField: NSViewRepresentable {
    /// Which parts the field edits.
    enum Parts: Equatable {
        /// Day, month and year.
        case date
        /// Hour and minute.
        case time
    }

    /// The parts it edits.
    let parts: Parts
    /// The time it shows and changes.
    @Binding var date: Date

    /// Make the field.
    ///
    /// - Parameter context: The representable's context.
    /// - Returns: The field, set up and showing the time.
    func makeNSView(context: Context) -> NSDatePicker {
        let picker: NSDatePicker = NSDatePicker()
        picker.datePickerStyle = .textField
        picker.datePickerMode = .single
        switch parts {
        case .date:
            picker.datePickerElements = [.yearMonthDay]
        case .time:
            picker.datePickerElements = [.hourMinute]
        }
        picker.isBezeled = false
        picker.isBordered = false
        picker.drawsBackground = false
        picker.focusRingType = .none
        picker.font = Typography.nsSystemFont(13)
        picker.textColor = NSColor(Palette.textPrimary)
        picker.dateValue = date
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setAccessibilityLabel(parts == .date ? "Date" : "Time")
        return picker
    }

    /// Show the bound time, the theme's text colour and the font at the text size.
    ///
    /// - Parameters:
    ///   - picker: The field.
    ///   - context: The representable's context.
    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.date = $date
        if picker.dateValue != date {
            picker.dateValue = date
        }
        let font: NSFont = Typography.nsSystemFont(13)
        if picker.font != font {
            picker.font = font
        }
        picker.textColor = NSColor(Palette.textPrimary)
    }

    /// Make the object that receives the field's changes.
    ///
    /// - Returns: The coordinator.
    func makeCoordinator() -> Coordinator {
        Coordinator(date: $date)
    }

    /// The size the field asks for.
    ///
    /// - Parameters:
    ///   - proposal: The proposed size (not used: the field has one size).
    ///   - picker: The field.
    ///   - context: The representable's context.
    /// - Returns: The field's fitting size.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView picker: NSDatePicker, context: Context) -> CGSize? {
        picker.fittingSize
    }

    /// Receives the field's changes.
    @MainActor
    final class Coordinator: NSObject {
        /// The bound time.
        var date: Binding<Date>

        /// Make a coordinator.
        ///
        /// - Parameter date: The bound time.
        init(date: Binding<Date>) {
            self.date = date
        }

        /// The user changed the field.
        ///
        /// - Parameter sender: The field.
        @objc func changed(_ sender: NSDatePicker) {
            date.wrappedValue = sender.dateValue
        }
    }
}
