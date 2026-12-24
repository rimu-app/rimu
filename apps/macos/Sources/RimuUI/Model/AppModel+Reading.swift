import Foundation

/// Settings › Reading: the rows of its two pop-up menus ("Email font",
/// "Email text size") and what choosing one of them stores.
extension AppModel {
    /// The "Email font" menu's rows: System, then New York and the installed
    /// families as read when the menu opened, a check on the current font.
    ///
    /// - Returns: The rows in order.
    func readingFontMenuRows() -> [GeneralMenuRow] {
        let current: String? = reading.fontFamily
        let system: GeneralMenuRow = GeneralMenuRow(
            title: ReadingSettings.systemTitle, dotIndex: nil, isCurrent: current == nil)
        let families: [GeneralMenuRow] = reading.fontMenuFamilies.map { family in
            GeneralMenuRow(title: family, dotIndex: nil, isCurrent: family == current)
        }
        return [system] + families
    }

    /// The "Email text size" menu's rows: the sizes in points, a check on the current one.
    ///
    /// - Returns: The rows in order.
    func readingTextSizeMenuRows() -> [GeneralMenuRow] {
        ReadingSettings.textSizes.map { size in
            GeneralMenuRow(title: "\(size)", dotIndex: nil, isCurrent: size == reading.textSize)
        }
    }

    /// Choose a row of the "Email font" menu: row 0 is System, the others
    /// the families in menu order. An index outside the menu does nothing.
    ///
    /// - Parameter index: The row.
    func chooseReadingFont(_ index: Int) {
        if index == 0 {
            reading.fontFamily = nil
            return
        }
        let families: [String] = reading.fontMenuFamilies
        if families.indices.contains(index - 1) {
            reading.fontFamily = families[index - 1]
        }
    }

    /// Choose a row of the "Email text size" menu. An index outside the menu does nothing.
    ///
    /// - Parameter index: The row.
    func chooseReadingTextSize(_ index: Int) {
        if ReadingSettings.textSizes.indices.contains(index) {
            reading.textSize = ReadingSettings.textSizes[index]
        }
    }
}
