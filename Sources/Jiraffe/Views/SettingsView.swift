import JiraffeCore
import SwiftUI

struct SettingsView: View {
    let activeConfig: JiraConfig?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var dotEnvPathDisplay: String = ".env"
    @State private var baseURLString: String = ""
    @State private var email: String = ""
    @State private var boardIdText: String = ""
    @State private var apiTokenInput: String = ""
    @State private var clearKeychainToken: Bool = false
    @State private var hasStoredKeychainToken: Bool = false
    @State private var tempoTokenInput: String = ""
    @State private var clearTempoKeychainToken: Bool = false
    @State private var hasStoredTempoKeychainToken: Bool = false
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Jira Connection Settings")
                .font(.title3.weight(.semibold))

            Form {
                Section("Active Source") {
                    LabeledContent("Credential Source") {
                        Text(activeConfig?.source.rawValue ?? CredentialSource.missing.rawValue)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Local .env") {
                        Text(dotEnvPathDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Section("Board & Account") {
                    TextField("Jira Base URL", text: $baseURLString)
                    TextField("Jira Email", text: $email)
                    TextField("Board ID", text: $boardIdText)
                }

                keychainTokenSection(
                    title: "API Key Override (Optional)",
                    hasStored: hasStoredKeychainToken,
                    storedPlaceholder: "Stored in Keychain (enter new key to replace)",
                    emptyPlaceholder: "Leave blank to use local .env",
                    clearLabel: "Remove Keychain override and fall back to local .env",
                    input: $apiTokenInput,
                    clearFlag: $clearKeychainToken
                )

                keychainTokenSection(
                    title: "Tempo API Token (Optional)",
                    hasStored: hasStoredTempoKeychainToken,
                    storedPlaceholder: "Stored in Keychain (enter new token to replace)",
                    emptyPlaceholder: "Leave blank to use TEMPO_API_TOKEN from .env",
                    clearLabel: "Remove Tempo Keychain override",
                    input: $tempoTokenInput,
                    clearFlag: $clearTempoKeychainToken
                )
            }
            .formStyle(.grouped)

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Reset Defaults") {
                    resetToDefaults()
                }
                .disabled(isSaving)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)

                Button("Save & Reload") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            await loadCurrentValuesAsync()
        }
    }

    @ViewBuilder
    private func keychainTokenSection(
        title: String,
        hasStored: Bool,
        storedPlaceholder: String,
        emptyPlaceholder: String,
        clearLabel: String,
        input: Binding<String>,
        clearFlag: Binding<Bool>
    ) -> some View {
        Section(title) {
            SecureField(hasStored ? storedPlaceholder : emptyPlaceholder, text: input)
            if hasStored {
                Toggle(clearLabel, isOn: clearFlag)
                    .font(.callout)
            }
        }
    }

    private func loadCurrentValuesAsync() async {
        let engine = JiraffeEngineProvider.shared
        await JiraffeEngineProvider.migrateLegacyUserDefaultsIfNeeded(using: engine)
        let snapshot = await engine.loadSettingsSnapshot()
        dotEnvPathDisplay = snapshot.dotEnvPathDisplay
        baseURLString = snapshot.settings.baseURLString
        email = snapshot.settings.email
        boardIdText = String(snapshot.settings.boardId)
        hasStoredKeychainToken = snapshot.hasKeychainToken
        clearKeychainToken = false
        apiTokenInput = ""
        hasStoredTempoKeychainToken = snapshot.hasTempoKeychainToken
        clearTempoKeychainToken = false
        tempoTokenInput = ""
    }

    private static func resolveTokenOverride(input: String, clear: Bool) -> String? {
        if clear { return "" }
        return input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : input
    }

    private func save() {
        errorMessage = nil
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedURL = URL(string: trimmedURL), JiraConfig.isSecureBaseURL(parsedURL) else {
            errorMessage = "Please enter a valid https:// Jira Base URL (e.g. https://your-domain.atlassian.net)."
            return
        }
        guard let boardId = Int(boardIdText.trimmingCharacters(in: .whitespacesAndNewlines)), boardId > 0 else {
            errorMessage = "Board ID must be a positive integer."
            return
        }

        let tokenOverride = Self.resolveTokenOverride(input: apiTokenInput, clear: clearKeychainToken)
        let tempoTokenOverride = Self.resolveTokenOverride(input: tempoTokenInput, clear: clearTempoKeychainToken)
        let settings = StoredSettings(baseURLString: trimmedURL, email: email, boardId: boardId)

        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await JiraffeEngineProvider.shared.saveSettings(
                    settings: settings,
                    apiTokenOverride: tokenOverride,
                    tempoTokenOverride: tempoTokenOverride
                )
                onSaved()
                dismiss()
            } catch {
                errorMessage = (error as? JiraffeError)?.localizedErrorMessage ?? error.localizedDescription
            }
        }
    }

    private func resetToDefaults() {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await JiraffeEngineProvider.shared.clearSettingsOverrides()
                await loadCurrentValuesAsync()
                onSaved()
                dismiss()
            } catch {
                errorMessage = (error as? JiraffeError)?.localizedErrorMessage ?? error.localizedDescription
            }
        }
    }
}
