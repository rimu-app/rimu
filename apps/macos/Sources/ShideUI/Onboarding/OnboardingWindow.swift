import ShideCore
import SwiftUI

/// The "Add Account" window (880×600, after the Figma "Onboarding" frames):
/// the welcome screen, then the account and server form. It closes itself
/// once the account is added; the first sync then shows in the main window.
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
                    .onChange(of: onboarding.phase) { _, phase in
                        switch phase {
                        case .added:
                            dismiss()
                        case .editing, .checking, .adding, .failed:
                            return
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
            }
        }
    }
}

/// The welcome screen: the mark, "Welcome to Shide", the provider buttons and
/// the Keychain note (Figma "Onboarding · Add account").
struct WelcomeView: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// Centred column, 20 apart, 44 from the bottom.
    var body: some View {
        VStack(spacing: 20) {
            ShideMark(size: 56)
            VStack(spacing: 8) {
                Text("Welcome to Shide")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(Palette.textPrimary)
                Text("All your mail, kept on this Mac. Search is instant and works offline.")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
            }
            VStack(spacing: 8) {
                ShideButton(title: "Sign in with Gmail", kind: .secondary, stretches: true) { model.choose(.gmail) }
                    .help("Uses an app password; sign-in with Google is not built yet")
                ShideButton(title: "Sign in with Outlook", kind: .secondary, stretches: true) { model.choose(.outlook) }
                    .help("Uses an app password; sign-in with Microsoft is not built yet")
                ShideButton(title: "Other IMAP account…", kind: .ghost, stretches: true) { model.choose(.other) }
            }
            .frame(width: 300)
            .padding(.top, 8)
            HStack(spacing: 6) {
                IconView(.shield, size: 12, color: Palette.textTertiary)
                Text("Passwords stay in Keychain. No telemetry, no Shide servers.")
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
struct AccountFormView: View {
    /// The onboarding model.
    @Bindable var model: OnboardingModel
    /// The first field to focus.
    @FocusState private var focused: FormField?

    /// The fields that can take focus first.
    enum FormField: Hashable {
        /// The address.
        case email
        /// The password.
        case password
    }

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
                serversColumn
            }
            OnboardingChecks(model: model)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if model.fixingAccountID == nil {
                    ShideButton(title: "Back", kind: .ghost) { model.back() }
                        .disabled(model.isBusy)
                }
                Spacer()
                if model.isBusy {
                    ProgressView().controlSize(.small)
                }
                ShideButton(title: "Connect", shortcut: "Enter", kind: .primary) {
                    Task { await model.connect() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.connectBlocker != nil || model.isBusy)
                .help(model.connectBlocker ?? "Check the login and add the account")
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 48)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(model.isBusy)
        .onAppear {
            focused = model.fixingAccountID == nil ? .email : .password
        }
    }

    /// Name, address and password.
    private var accountColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            columnHeader("Account")
            OnboardingField(label: "Name") {
                TextField("", text: $model.name, prompt: Text("Your name"))
            }
            OnboardingField(label: "Email") {
                TextField("", text: Binding(get: { model.email }, set: { model.setEmail($0) }), prompt: Text("you@example.org"))
                    .focused($focused, equals: .email)
                    .disabled(model.fixingAccountID != nil)
            }
            OnboardingField(label: "Password or app password") {
                SecureField("", text: $model.password)
                    .focused($focused, equals: .password)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// IMAP and SMTP servers and the user name.
    private var serversColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            columnHeader("Servers")
            OnboardingField(label: "IMAP server") {
                serverRow(host: $model.imapHost, port: $model.imapPort, security: "TLS")
            }
            OnboardingField(label: "SMTP server") {
                serverRow(host: $model.smtpHost, port: $model.smtpPort, security: model.smtpPort == "465" ? "TLS" : "STARTTLS")
            }
            OnboardingField(label: "Username") {
                Text(model.email.isEmpty ? "Same as the address" : model.email)
                    .foregroundStyle(model.email.isEmpty ? Palette.textTertiary : Palette.textPrimary)
                    .help("The address is the user name")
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
    /// - Returns: The row.
    private func serverRow(host: Binding<String>, port: Binding<String>, security: String) -> some View {
        HStack(spacing: 4) {
            TextField("", text: host, prompt: Text("imap.example.org"))
            Text("·").foregroundStyle(Palette.textTertiary)
            TextField("", text: port)
                .frame(width: 40)
            Text("· \(security)").foregroundStyle(Palette.textTertiary)
        }
    }

    /// A Section-style column header.
    ///
    /// - Parameter title: "Account" or "Servers".
    /// - Returns: The header.
    private func columnHeader(_ title: String) -> some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: 14)
    }
}

/// The Figma "Text field": a label (Regular 12/16, text/secondary) over a
/// 32 pt input (radius 6, bg/surface, border/strong, padding 6/10), 6 apart.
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
                .frame(height: 16)
            content()
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1))
                .accessibilityLabel(label)
        }
    }
}

/// The checks box under the form (radius 8, bg/window, padding 10/12):
/// what is being checked, what passed, or why it failed.
struct OnboardingChecks: View {
    /// The onboarding model.
    let model: OnboardingModel

    /// The lines for the current phase.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch model.phase {
            case .editing:
                line(.refresh, model.connectBlocker ?? "Ready to check the IMAP and SMTP login.", Palette.textTertiary)
            case .checking:
                line(.refresh, "Checking the IMAP and SMTP login…", Palette.textTertiary)
            case .adding:
                line(.check, "Signed in to IMAP and SMTP", Palette.textSecondary)
                line(.refresh, "Saving the password in Keychain and adding the account…", Palette.textTertiary)
            case .added:
                line(.check, "Account added. The first sync starts now.", Palette.textSecondary)
            case .failed(let error):
                line(.alert, error.text, Palette.danger)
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
            IconView(icon, size: 14, color: color)
            Text(text)
                .font(Typography.callout)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
