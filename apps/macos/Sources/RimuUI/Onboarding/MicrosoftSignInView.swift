import RimuCore
import SwiftUI

/// The Microsoft step (Figma "Onboarding · Sign in with Microsoft"): reached
/// from the welcome screen's "Sign in with Outlook", and as "Sign in again"
/// for an account that signs in with Microsoft. The name and address in the
/// form's field style, 376 wide, then "Continue with Microsoft", which opens
/// Microsoft's page in the browser. While waiting it says "Finish signing in
/// in your browser…" with Cancel, as the Google step does.
struct MicrosoftSignInView: View {
    /// The onboarding model.
    @Bindable var model: OnboardingModel
    /// The field with the cursor.
    @FocusState private var focused: OnboardingFocus?

    /// Padding 8/48/28/48, 18 apart, like the form.
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title)
                    .font(Typography.title)
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                Text(model.subtitle)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                OnboardingField(label: "Name") {
                    TextField("", text: $model.name, prompt: Text("Your name"))
                        .focused($focused, equals: .name)
                }
                OnboardingField(label: "Email") {
                    TextField("", text: Binding(get: { model.email }, set: { model.setEmail($0) }), prompt: Text("you@outlook.com"))
                        .focused($focused, equals: .email)
                        .disabled(model.fixingAccountID != nil)
                }
            }
            .frame(width: 376)
            .disabled(model.isBusy)
            OnboardingChecks(model: model)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if model.fixingAccountID == nil {
                    RimuButton(title: "Back", kind: .ghost) { model.back() }
                }
                Spacer()
                MicrosoftContinueButtons(model: model)
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 48)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            focused = model.initialFocus
        }
    }
}

/// The trailing buttons of a screen that signs in with Microsoft (the
/// Microsoft step and the form with a Microsoft IMAP host): "Continue with
/// Microsoft" with the Enter key, or, while the browser step runs, the
/// spinner and Cancel.
struct MicrosoftContinueButtons: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// The spinner while an attempt runs, then Cancel or the primary button.
    var body: some View {
        if model.phase == .waitingForBrowser {
            ProgressView().controlSize(.small)
            RimuButton(title: "Cancel", kind: .secondary) { model.cancelMicrosoftSignIn() }
        } else {
            if model.isBusy {
                ProgressView().controlSize(.small)
            }
            RimuButton(title: MicrosoftSetup.continueTitle, shortcut: "Enter", kind: .primary) {
                Task { await model.continueWithMicrosoft() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canContinueWithMicrosoft)
            .help(model.microsoftBlocker ?? "Opens Microsoft’s sign-in page in your browser")
        }
    }
}
