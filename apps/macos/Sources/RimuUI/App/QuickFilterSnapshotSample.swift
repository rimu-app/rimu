import Foundation

/// Development aid for photographing the quick filters of the mailbox list
/// (`RIMU_SNAPSHOT_QUICK_FILTER=<names>`): switches the named filters on
/// before the keys are typed, as clicks on their toolbar buttons would. Names are
/// `unread`, `starred` and `attachments`, separated by commas.
@MainActor
enum QuickFilterSnapshotSample {
    /// The filter a name stands for.
    ///
    /// - Parameter name: One name of the list.
    /// - Returns: The filter, or `nil` for an unknown name.
    static func filter(named name: String) -> QuickFilter? {
        QuickFilter.allCases.first { $0.title.lowercased() == name.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    /// Switch the named filters on in the main window.
    ///
    /// - Parameters:
    ///   - names: The `RIMU_SNAPSHOT_QUICK_FILTER` text.
    ///   - model: The window model.
    static func apply(_ names: String, to model: AppModel) async {
        for name in names.split(separator: ",") {
            guard let filter = filter(named: String(name)), !model.list.filters.contains(filter) else {
                continue
            }
            await model.toggleQuickFilter(filter)
        }
    }
}
