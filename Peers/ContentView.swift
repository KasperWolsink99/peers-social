import NearbyConnections
import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)

                Text("Nearby Connections")
                    .font(.title.bold())

                Text("The Google Nearby Connections package is linked and ready to use.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("Peers")
        }
    }
}

#Preview {
    ContentView()
}
