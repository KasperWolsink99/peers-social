import SwiftUI

struct MainView: View {
    let profile: Profile

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.tint)

                Text(profile.name)
                    .font(.title.bold())

                Text("@\(profile.username)")
                    .foregroundStyle(.secondary)

                if !profile.bio.isEmpty {
                    Text(profile.bio)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
            .padding()
            .navigationTitle("Peers")
        }
    }
}
