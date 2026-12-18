import SwiftUI

/// "Search encrypted mail" in Settings › General (Figma "Settings ·
/// General, search encrypted mail"): a form row without a label, under
/// "Search by meaning" in the "Search:" group: the checkbox with its
/// title. Off until the user turns it on; on, mail that Rimu can open is
/// listed and searched by what is inside it.
struct SearchEncryptedMailRow: View {
    /// The window model (the choice).
    let model: AppModel

    /// The checkbox.
    var body: some View {
        FormRow(title: "", controlHeight: CheckboxLook.lineHeight) {
            RimuCheckbox(
                "Search encrypted mail",
                isOn: Binding(
                    get: { model.encryption.searchesEncryptedMail },
                    set: { model.setSearchEncryptedMail($0) }
                ))
        }
    }
}
