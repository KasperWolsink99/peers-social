import SwiftUI

struct ProfileCreationView: View {
    let errorMessage: String?
    let onSave: (_ username: String, _ name: String, _ bio: String) -> Void

    @State private var username = ""
    @State private var name = ""
    @State private var bio = ""

    private var canSave: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Profile") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Name", text: $name)

                    TextField("Bio", text: $bio, axis: .vertical)
                        .lineLimit(3...6)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button("Save Profile") {
                        onSave(username, name, bio)
                    }
                    .disabled(!canSave)
                }
            }
            .navigationTitle("Create Profile")
        }
    }
}
