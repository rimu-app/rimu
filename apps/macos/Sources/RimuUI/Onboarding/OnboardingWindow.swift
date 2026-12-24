import RimuCore
import SwiftUI

/// The "Add Account" window (880×600, after the Figma "Onboarding" frames):
/// the welcome screen, then the account and server form. It closes itself
/// once the account is added (after the "Search by meaning" step, when that
/// is still to be answered); the first sync then shows in the main window.
public struct OnboardingWindow: View {
    /// The scene id used to open the window.
    public static let sceneID: String = "onboarding"

    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// Closes this window.
    @Environment(\.dismiss) private var dismiss: DismissAction
    /// Places the traffic lights on the 44 pt title row.
    @State private var trafficLights: TrafficLights = TrafficLights(firstCentreX: 24, centreY: 22)

    /// Create the window content.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// The current step, or nothing (closing) when no onboarding is running.
    public var body: some View {
        Group {
            if let app = launcher.model, let onboarding = app.onboarding {
                content(onboarding)
                    .onChange(of: onboarding.isFinished) { _, finished in
                        if finished {
                            dismiss()
                        }
                    }
                    .onDisappear { app.onboardingClosed() }
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        // 600 pt in all: 572 below the hidden title bar's 28 pt, which the content extends into.
        .frame(width: 880, height: 572)
        .ignoresSafeArea(.container, edges: .top)
        .background(Palette.surface.ignoresSafeArea())
        .tint(Palette.accent)
        .background(WindowReader { window in
            trafficLights.attach(to: window)
            window?.isMovableByWindowBackground = true
        })
        .onDisappear { trafficLights.detach() }
    }

    /// The step's view under the 44 pt title row.
    ///
    /// - Parameter onboarding: The model.
    /// - Returns: The view.
    @ViewBuilder
    private func content(_ onboarding: OnboardingModel) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 44)
            switch onboarding.step {
            case .welcome:
                WelcomeView(model: onboarding)
            case .form:
                AccountFormView(model: onboarding)
            case .google:
                GoogleSignInView(model: onboarding)
            case .microsoft:
                MicrosoftSignInView(model: onboarding)
            case .meaning:
                SearchByMeaningStepView(
                    modelSize: launcher.model?.searchModelSize ?? 0,
                    onChoice: { onboarding.chooseSearchByMeaning($0) })
            }
        }
    }
}

/// The "Search by meaning" step (Figma 392:45981), shown once an account
/// was added while the user has not chosen yet: the sparkles icon at 40 pt,
/// the title, one line, "Turn on" (Enter) over "Not now", 300 wide, and the
/// note with the shield. Laid out like the welcome screen.
struct SearchByMeaningStepView: View {
    /// The model's size in bytes, for the note.
    let modelSize: UInt64
    /// Called with the answer.
    let onChoice: (Bool) -> Void

    /// Centred column, 20 apart, 44 from the bottom.
    var body: some View {
        VStack(spacing: 20) {
            IconView(.sparkles, size: Metrics.scaled(40), color: Palette.textSecondary)
                .frame(width: Metrics.scaled(40), height: Metrics.scaled(40))
            VStack(spacing: 8) {
                Text(SearchModelText.title)
                    .font(.system(size: Typography.size(26), weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(Palette.textPrimary)
                Text(SearchModelText.pitch)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
            }
            VStack(spacing: 8) {
                RimuButton(title: "Turn on", shortcut: "Enter", kind: .primary, stretches: true) { onChoice(true) }
                    .keyboardShortcut(.defaultAction)
                RimuButton(title: "Not now", kind: .ghost, stretches: true) { onChoice(false) }
            }
            .frame(width: Metrics.scaled(300))
            .padding(.top, 8)
            HStack(spacing: 6) {
                IconView(.shield, size: Metrics.scaled(12), color: Palette.textTertiary)
                Text(SearchModelText.note(total: modelSize))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.top, 16)
        }
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The welcome screen: the mark, "Welcome to Rimu", the provider buttons and
/// the Keychain note (Figma "Onboarding · Add account").
struct WelcomeView: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// Centred column, 20 apart, 44 from the bottom.
    var body: some View {
        VStack(spacing: 20) {
            RimuMark(size: 56)
            VStack(spacing: 8) {
                Text("Welcome to Rimu")
                    .font(.system(size: Typography.size(26), weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(Palette.textPrimary)
                Text("All your mail, kept on this Mac. Search is instant and works offline.")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
            }
            VStack(spacing: 8) {
                RimuButton(title: "Sign in with Gmail", kind: .secondary, stretches: true) { model.choose(.gmail) }
                    .help("Uses an app password; Rimu shows how to get one")
                RimuButton(title: "Sign in with Outlook", kind: .secondary, stretches: true) { model.choose(.outlook) }
                RimuButton(title: "Other IMAP account…", kind: .ghost, stretches: true) { model.choose(.other) }
            }
            .frame(width: Metrics.scaled(300))
            .padding(.top, 8)
            HStack(spacing: 6) {
                IconView(.shield, size: Metrics.scaled(12), color: Palette.textTertiary)
                Text("Passwords stay in your Keychain. Rimu collects nothing.")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.top, 16)
        }
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The account and server form (Figma "Onboarding · Manual IMAP"): the
/// title, two columns (Account; Servers), the checks box, Back and Connect.
/// In the Gmail layout (Figma "Onboarding · Gmail app password") the second
/// column is the guide to getting an app password instead of the servers.
/// When another domain's mail turns out to be Google's, a notice takes the
/// checks box's place while the form is being filled in; while the IMAP host
/// is Microsoft's, the Microsoft notice does (Figma "Onboarding · Microsoft
/// address, sign-in offered"), the password field is dimmed and "Continue
/// with Microsoft" takes Connect's place.
struct AccountFormView: View {
    /// The onboarding model.
    @Bindable var model: OnboardingModel
    /// The field with the cursor.
    @FocusState private var focused: OnboardingFocus?

    /// Padding 8/48/28/48, 18 apart.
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
            HStack(alignment: .top, spacing: 32) {
                accountColumn
                if model.usesGmailGuide {
                    GmailGuideColumn(model: model)
                } else {
                    serversColumn
                }
            }
            .disabled(model.isBusy)
            if model.showsMicrosoftNotice {
                MicrosoftHostNotice()
            } else if model.showsGoogleNotice {
                GoogleHostedNotice(model: model)
            } else {
                OnboardingChecks(model: model)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if model.fixingAccountID == nil {
                    RimuButton(title: "Back", kind: .ghost) { model.back() }
                        .disabled(model.isBusy)
                } else if model.editsServers {
                    RimuButton(title: "Cancel", kind: .ghost) { model.cancelEditingServers() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(!model.canCancelEditing)
                } else if model.switchingToAppPassword {
                    // Where Back sits when adding: the way back to the Google step.
                    RimuButton(title: OnboardingModel.useGoogleSignInTitle, kind: .ghost) { model.useGoogleSignInInstead() }
                        .disabled(model.isBusy)
                }
                Spacer()
                if model.usesMicrosoftSignIn {
                    MicrosoftContinueButtons(model: model)
                } else {
                    if model.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    RimuButton(title: model.connectTitle, shortcut: "Enter", kind: .primary) {
                        Task { await model.connect() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConnect)
                    .help(model.connectBlocker ?? model.connectHelp)
                }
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

    /// Name, address and password.
    private var accountColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnboardingColumnHeader(title: "Account")
            OnboardingField(label: "Name") {
                TextField("", text: $model.name, prompt: Text("Your name"))
                    .focused($focused, equals: .name)
            }
            if model.editsServers {
                ReadOnlyField(label: "Email", value: model.email)
            } else {
                OnboardingField(label: model.usesGmailGuide ? "Gmail address" : "Email") {
                    TextField(
                        "", text: Binding(get: { model.email }, set: { model.setEmail($0) }),
                        prompt: Text(model.usesGmailGuide ? "you@gmail.com" : "you@example.org")
                    )
                    .focused($focused, equals: .email)
                    .disabled(model.fixingAccountID != nil)
                }
            }
            OnboardingField(label: model.passwordLabel) {
                SecureField("", text: $model.password)
                    .lineLimit(1)
                    .focused($focused, equals: .password)
                    .overlay(alignment: .leading) { savedPassword }
            }
            // Microsoft takes no password here: the field is dimmed (35 %) and takes no input.
            .opacity(model.usesMicrosoftSignIn ? 0.35 : 1)
            .disabled(model.usesMicrosoftSignIn)
        }
        .frame(maxWidth: .infinity)
    }

    /// Dots in the text's colour while an empty field keeps the saved
    /// password: it looks filled in, and typing replaces it. (A prompt
    /// would be grey: a secure field ignores its colour.)
    @ViewBuilder private var savedPassword: some View {
        if model.keepsSavedPassword && model.password.isEmpty {
            Text(OnboardingModel.savedPasswordDots)
                .foregroundStyle(Palette.textPrimary)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// IMAP and SMTP servers and the user name.
    private var serversColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnboardingColumnHeader(title: "Servers")
            OnboardingField(label: "IMAP server") {
                serverRow(host: $model.imapHost, port: $model.imapPort, security: "TLS", focus: .imapHost)
            }
            OnboardingField(label: "SMTP server") {
                serverRow(host: $model.smtpHost, port: $model.smtpPort, security: model.smtpPort == "465" ? "TLS" : "STARTTLS")
            }
            OnboardingField(label: "Username") {
                // Follows the address until edited; clearing it follows the address again.
                TextField(
                    "", text: Binding(get: { model.username }, set: { model.setUsername($0) }),
                    prompt: Text("you@example.org"))
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// "host · port · TLS" as one input.
    ///
    /// - Parameters:
    ///   - host: The host.
    ///   - port: The port.
    ///   - security: The security shown after the port.
    ///   - focus: What the host field is called for the cursor, if anything.
    /// - Returns: The row.
    private func serverRow(
        host: Binding<String>, port: Binding<String>, security: String, focus: OnboardingFocus? = nil
    ) -> some View {
        HStack(spacing: 4) {
            TextField("", text: host, prompt: Text("imap.example.org"))
                .modifier(OptionalFocus(focused: $focused, field: focus))
            Text("·").foregroundStyle(Palette.textTertiary)
            TextField("", text: port)
                .frame(width: Metrics.scaled(40))
            Text("· \(security)").foregroundStyle(Palette.textTertiary)
        }
    }
}

/// A Section-style column header ("Account", "Servers", "Get an app password").
struct OnboardingColumnHeader: View {
    /// The header's text.
    let title: String

    /// Section type, text/tertiary, 14 high.
    var body: some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
    }
}

/// The Gmail layout's second column (Figma "Onboarding · Gmail app
/// password"): "Get an app password", three numbered steps, the buttons
/// that open Google's pages, and the servers the form uses.
struct GmailGuideColumn: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// 12 apart like the account column; the steps 8 apart. 216 high in
    /// all, as in the frame: 14, steps 36 + 36 + 18, buttons 28, caption 32.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnboardingColumnHeader(title: "Get an app password")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(GmailSetup.steps.indices, id: \.self) { (index: Int) in
                    HStack(alignment: .top, spacing: 8) {
                        // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
                        Text("\(index + 1).")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textTertiary)
                            .padding(.vertical, 1)
                        Text(GmailSetup.steps[index])
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .lineSpacing(2)
                            .padding(.vertical, 1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: 8) {
                RimuButton(title: "Open App passwords", kind: .secondary) { model.openAppPasswords() }
                RimuButton(title: "2-Step Verification", kind: .ghost) { model.openTwoStepVerification() }
            }
            // Callout is 12/16 in the design: 1 between lines and half a point above and below the 15 pt line.
            Text(GmailSetup.serversCaption)
                .font(Typography.callout)
                .foregroundStyle(Palette.textTertiary)
                .lineSpacing(1)
                .padding(.vertical, 0.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The notice in the checks box's place when another domain's mail is
/// Google's (radius 8, bg/window, padding 10/12): the key icon, the text
/// and "How to get one", which switches the form to the Gmail layout.
struct GoogleHostedNotice: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// Icon, text, then the button at the trailing edge.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.key, size: Metrics.scaled(14), color: Palette.textSecondary)
            Text(GmailSetup.hostedNotice)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            RimuButton(title: "How to get one", kind: .secondary) { model.showGmailGuide() }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The notice in the checks box's place while the IMAP host is Microsoft's
/// (Figma "Onboarding · Microsoft address, sign-in offered"; built like the Google notice:
/// radius 8, bg/window, padding 10/12): the info icon and the text, no button.
struct MicrosoftHostNotice: View {
    /// Icon, then the text.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.info, size: Metrics.scaled(14), color: Palette.textSecondary)
            Text(MicrosoftSetup.notice)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The Figma "Text field": a label (Regular 12/16, text/secondary) over a
/// 32 pt input (radius 6, bg/surface, border/control, padding 6/10), 6 apart.
struct OnboardingField<Content: View>: View {
    /// The label.
    let label: String
    /// The input.
    @ViewBuilder let content: () -> Content

    /// Label and input.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .frame(height: Metrics.scaled(16))
            content()
                .textFieldStyle(.plain)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .frame(height: Metrics.scaled(32))
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
                .accessibilityLabel(label)
        }
    }
}

/// A field that cannot be changed (Figma "Email" in "Settings · Accounts" and
/// "Edit servers"): the label over the value as plain text, 6 apart, the
/// value 30 high, without a box.
struct ReadOnlyField: View {
    /// The label.
    let label: String
    /// The value; it can be selected and copied.
    let value: String

    /// Label over value.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .frame(height: Metrics.scaled(16))
            Text(value)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .textSelection(.enabled)
                .padding(.trailing, 10)
                .frame(height: Metrics.scaled(30))
                .accessibilityLabel(label)
                .accessibilityValue(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lets a text field take the cursor by name, when it has one.
private struct OptionalFocus: ViewModifier {
    /// The field with the cursor.
    let focused: FocusState<OnboardingFocus?>.Binding
    /// This field's name, if any.
    let field: OnboardingFocus?

    /// The field, focusable by name.
    ///
    /// - Parameter content: The text field.
    /// - Returns: The field.
    func body(content: Content) -> some View {
        if let field {
            content.focused(focused, equals: field)
        } else {
            content
        }
    }
}

/// The checks box under the form (radius 8, bg/window, padding 10/12):
/// what is being checked, what passed, or why it failed.
struct OnboardingChecks: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// What stops the user from continuing while editing, if anything.
    private var blocker: String? {
        switch model.step {
        case .google:
            return model.googleBlocker
        case .microsoft:
            return model.microsoftBlocker
        case .welcome, .form, .meaning:
            return model.usesMicrosoftSignIn ? model.microsoftBlocker : model.connectBlocker
        }
    }

    /// The box, or nothing while the form is being filled in. The design
    /// shows this box for checks in progress and their results only; idle
    /// "ready" or "enter your address" lines were never part of it. What is
    /// still missing is the help text of the disabled button instead.
    @ViewBuilder var body: some View {
        if case .editing = model.phase {
            EmptyView()
        } else {
            lines
        }
    }

    /// The lines for the current phase.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch model.phase {
            case .editing:
                line(.alert, blocker ?? "", Palette.textTertiary)
            case .waitingForBrowser:
                line(.refresh, "Finish signing in in your browser…", Palette.textSecondary)
            case .checking:
                line(.refresh, "Checking the sign-in…", Palette.textTertiary)
            case .adding:
                line(.check, "Signed in", Palette.textSecondary)
                if !model.editsServers {
                    line(.refresh, "Adding the account…", Palette.textTertiary)
                }
            case .added:
                line(
                    .check, model.editsServers ? "Signed in" : "Account added. Downloading your mail.", Palette.textSecondary)
            case .failed(let error):
                line(.alert, model.failureText(error), Palette.danger)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// One check line.
    ///
    /// - Parameters:
    ///   - icon: The icon.
    ///   - text: The text.
    ///   - color: The text colour.
    /// - Returns: The line.
    private func line(_ icon: Icon, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            IconView(icon, size: Metrics.scaled(14), color: color)
            Text(text)
                .font(Typography.callout)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The Google step (signing in again to an account that signs in with
/// Google): the address and name in the form's field style, then
/// "Continue with Google", which opens Google's page in the browser. While
/// waiting it says "Finish signing in in your browser…" with Cancel.
struct GoogleSignInView: View {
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
                OnboardingField(label: "Gmail address") {
                    TextField("", text: Binding(get: { model.email }, set: { model.setEmail($0) }), prompt: Text("you@gmail.com"))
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
                } else if model.canSwitchToAppPassword {
                    // Where Back sits when adding: the app-password form for this account.
                    RimuButton(title: OnboardingModel.useAppPasswordTitle, kind: .ghost) { model.useAppPasswordInstead() }
                        .disabled(model.isBusy)
                }
                Spacer()
                if model.phase == .waitingForBrowser {
                    ProgressView().controlSize(.small)
                    RimuButton(title: "Cancel", kind: .secondary) { model.cancelGoogleSignIn() }
                } else {
                    if model.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    RimuButton(title: "Continue with Google", shortcut: "Enter", kind: .primary) {
                        Task { await model.continueWithGoogle() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.googleBlocker != nil || model.isBusy)
                    .help(model.googleBlocker ?? "Opens Google's sign-in page in your browser")
                }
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
