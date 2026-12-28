import Defaults
import SwiftUI

struct LampSettingsView: View {
    @State private var baseURL = Defaults[.lampBaseURL]
    @State private var token = LampKeychain.read() ?? ""
    @State private var saveFailed = false

    var body: some View {
        Form {
            Section {
                TextField("Base URL", text: $baseURL, prompt: Text("https://lamp.example.com"))
                SecureField("Token", text: $token)
                if saveFailed { Text("Could not save the token to the Keychain").foregroundStyle(.red) }
            } header: {
                Text("The Lamp")
            }
            Button("Save") {
                Defaults[.lampBaseURL] = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                saveFailed = !LampKeychain.save(token.trimmingCharacters(in: .whitespacesAndNewlines))
                Task { await LampStore.shared.refresh() }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Lamp")
    }
}
