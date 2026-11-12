import PhotosUI
import SwiftUI

/// The round photo (or initials) used on the dashboard and in Settings.
struct ProfileAvatar: View {
    @Environment(UserProfile.self) private var profile
    @Environment(\.palette) private var palette
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let photo = profile.photo {
                Image(uiImage: photo).resizable().scaledToFill()
            } else {
                Text(profile.initials).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(palette.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.accent.opacity(0.15))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(palette.separator, lineWidth: 0.5))
        .accessibilityLabel(profile.fullName.isEmpty ? "Your profile" : profile.fullName)
    }
}

/// Name, photo, email and phone — stored only on this iPhone.
struct ProfileView: View {
    @Environment(UserProfile.self) private var profile
    @Environment(\.palette) private var palette
    @State private var pick: PhotosPickerItem?

    var body: some View {
        @Bindable var profile = profile
        Form {
            Section {
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        ProfileAvatar(size: 96)
                        PhotosPicker(selection: $pick, matching: .images) {
                            Text(profile.photo == nil ? "Add photo" : "Change photo").font(.callout.weight(.semibold))
                        }
                        if profile.photo != nil {
                            Button("Remove photo", role: .destructive) { profile.setPhoto(nil) }.font(.caption)
                        }
                    }
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            Section("Name") {
                TextField("First name", text: $profile.firstName).textContentType(.givenName)
                TextField("Last name", text: $profile.lastName).textContentType(.familyName)
            }
            Section {
                TextField("Email", text: $profile.email)
                    .textContentType(.emailAddress).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Phone", text: $profile.phone).textContentType(.telephoneNumber).keyboardType(.phonePad)
            } header: {
                Text("Contact")
            } footer: {
                Text("Kept only on this iPhone. Third Eye never sends your name, photo, email or phone to an AI provider, your PC or anyone else.")
            }
        }
        .skinRows()
        .skinScreen()
        .navigationTitle("Profile")
        .onChange(of: pick) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                profile.setPhoto(data)
                pick = nil
            }
        }
    }
}
