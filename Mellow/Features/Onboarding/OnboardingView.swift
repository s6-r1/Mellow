import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum LoginMethodTab: String, CaseIterable, Identifiable, Sendable {
    case qrScreenshot = "QR Screenshot"
    case directLogin = "Direct Login"
    case universitySSO = "University SSO"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .qrScreenshot:
            return "qrcode.viewfinder"
        case .directLogin:
            return "person.badge.key"
        case .universitySSO:
            return "building.columns"
        }
    }
}

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss

    var authManager: AuthManager
    var canDismiss: Bool = false

    @State private var selectedTab: LoginMethodTab = .qrScreenshot
    @State private var siteURLText: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var isDropTargeted = false
    @State private var isFileImporterPresented = false
    @State private var localValidationError: String?
    @State private var portalTarget: PortalLaunchTarget?

    @Namespace private var tabNamespace

    var body: some View {
        VStack(spacing: 22) {
            headerSection

            tabBar

            Group {
                switch selectedTab {
                case .qrScreenshot:
                    qrScreenshotTab
                case .directLogin:
                    directLoginTab
                case .universitySSO:
                    ssoLoginTab
                }
            }
            .frame(maxWidth: .infinity)

            if let errorMessage = localValidationError ?? authManager.authErrorMessage {
                errorBanner(errorMessage)
            }
        }
        .padding(28)
        .frame(width: 560)
        .onAppear {
            if siteURLText.isEmpty && !authManager.pendingSiteURLString.isEmpty {
                siteURLText = authManager.pendingSiteURLString
            }
        }
        .onChange(of: authManager.pendingSiteURLString) { _, newValue in
            if !newValue.isEmpty {
                siteURLText = newValue
            }
        }
        .onChange(of: authManager.activeAccountID) { oldValue, newValue in
            if canDismiss && newValue != nil && newValue != oldValue {
                dismiss()
            }
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleFileImportResult(result)
        }
        .sheet(item: $portalTarget) { target in
            PortalWebLoginSheet(initialURL: target.url, authManager: authManager)
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top) {
            HStack(spacing: 14) {
                Image(systemName: "graduationcap.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 46, height: 46)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.2)), in: .rect(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect to Moodle")
                        .font(.title2.weight(.semibold))
                    Text("Sign in via Moodle Mobile QR screenshot, direct credentials, or university SSO. Multiple sites and accounts are saved separately.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            if canDismiss {
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.glass)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(LoginMethodTab.allCases) { tab in
                let isSelected = tab == selectedTab
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedTab = tab
                        localValidationError = nil
                        authManager.clearErrors()
                    }
                } label: {
                    Label(tab.rawValue, systemImage: tab.systemImage)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.22))
                                    .overlay {
                                        Capsule()
                                            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                                    }
                                    .matchedGeometryEffect(id: "activeTab", in: tabNamespace)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.05), in: .capsule)
    }

    private var qrScreenshotTab: some View {
        VStack(spacing: 16) {
            VStack(spacing: 14) {
                Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "qrcode.viewfinder")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)

                VStack(spacing: 4) {
                    Text("Drop Moodle Mobile QR Screenshot Here")
                        .font(.headline)
                    Text("Drag an image from Finder, paste a screenshot (⌘V), or choose a PNG, JPEG, or HEIC file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            pasteScreenshotFromClipboard()
                        } label: {
                            Label("Paste Screenshot", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut("v", modifiers: .command)

                        Button {
                            isFileImporterPresented = true
                        } label: {
                            Label("Choose File…", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 20)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.03))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.5, dash: [7, 5])
                    )
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let firstURL = urls.first else { return false }
                localValidationError = nil
                Task {
                    await authManager.processQRImageFile(firstURL)
                }
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }

            if authManager.isProcessingAuth {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning QR code with Vision…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let outcome = authManager.lastQRScanOutcome {
                qrOutcomeCard(outcome)
            }
        }
    }

    @ViewBuilder
    private func qrOutcomeCard(_ outcome: QRScanOutcome) -> some View {
        switch outcome {
        case .decodedAutoLogin(let siteURL, let userID, _):
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Login QR Detected")
                        .font(.subheadline.weight(.semibold))
                    Text("Site: \(siteURL.host() ?? siteURL.absoluteString) • User ID \(userID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .decodedDirectToken(let siteURL, let siteSignature, let tokenPreview):
            HStack(spacing: 12) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Direct Token QR Decoded (\(tokenPreview))")
                        .font(.subheadline.weight(.semibold))
                    Text(siteURL?.absoluteString ?? siteSignature ?? "Token extracted cleanly")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .detectedSiteURLOnly(let siteURL):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .foregroundStyle(.tint)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Site Address Detected")
                            .font(.subheadline.weight(.semibold))
                        Text("\(siteURL.absoluteString) does not include an auto-login token. Continue with Direct Login or University SSO.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Button("Use Direct Login") {
                        siteURLText = siteURL.absoluteString
                        selectedTab = .directLogin
                    }
                    .buttonStyle(.glassProminent)

                    Button("Use University SSO") {
                        siteURLText = siteURL.absoluteString
                        selectedTab = .universitySSO
                    }
                    .buttonStyle(.glass)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var directLoginTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Moodle Site URL")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("https://moodle.example.edu", text: $siteURLText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Username")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("University username or email", text: $username)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Password")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button {
                    localValidationError = nil
                    Task {
                        await authManager.signInDirect(
                            siteURLString: siteURLText,
                            username: username,
                            password: password
                        )
                    }
                } label: {
                    if authManager.isProcessingAuth {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Sign In")
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(
                    siteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    password.isEmpty ||
                    authManager.isProcessingAuth
                )
            }
            .padding(.top, 4)
        }
        .padding(18)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        }
    }

    private var ssoLoginTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Student Portal or Moodle URL")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("https://portal.example.edu or https://moodle.example.edu", text: $siteURLText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            Text("Sign in through your university's student services portal and click the Moodle link to auto-login. Mellow will capture your Moodle mobile session automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    localValidationError = nil
                    Task {
                        await authManager.signInWithSSO(siteURLString: siteURLText)
                    }
                } label: {
                    Text("Direct Moodle SSO")
                }
                .buttonStyle(.glass)
                .disabled(
                    siteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    authManager.isProcessingAuth
                )

                Spacer()

                Button {
                    localValidationError = nil
                    do {
                        let url = try authManager.validateSiteURL(siteURLText)
                        portalTarget = PortalLaunchTarget(url: url)
                    } catch {
                        localValidationError = error.localizedDescription
                    }
                } label: {
                    Label("Open Student Portal", systemImage: "globe")
                }
                .buttonStyle(.glassProminent)
                .disabled(
                    siteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    authManager.isProcessingAuth
                )
            }
        }
        .padding(18)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func pasteScreenshotFromClipboard() {
        localValidationError = nil
        let pasteboard = NSPasteboard.general

        if let data = pasteboard.data(forType: .png) {
            Task { await authManager.processQRImageData(data) }
            return
        }

        if let tiffData = pasteboard.data(forType: .tiff) {
            Task { await authManager.processQRImageData(tiffData) }
            return
        }

        if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation {
            Task { await authManager.processQRImageData(tiff) }
            return
        }

        if let fileURLString = pasteboard.string(forType: .fileURL),
           let fileURL = URL(string: fileURLString) {
            Task { await authManager.processQRImageFile(fileURL) }
            return
        }

        localValidationError = "No image found on the clipboard. Take or copy a screenshot of your Moodle QR code and press ⌘V."
    }

    private func handleFileImportResult(_ result: Result<[URL], any Error>) {
        localValidationError = nil
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                await authManager.processQRImageFile(url)
            }
        case .failure(let error):
            localValidationError = error.localizedDescription
        }
    }
}

private struct PortalLaunchTarget: Identifiable {
    let id = UUID()
    let url: URL
}

#if DEBUG
#Preview {
    OnboardingView(authManager: AuthManager.previewAuthenticated(accounts: []), canDismiss: false)
}
#endif
