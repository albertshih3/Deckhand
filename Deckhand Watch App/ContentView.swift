import SwiftUI

/// v1 placeholder until the watch app (stack list and quick actions) arrives in v1.x.
struct ContentView: View {
    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Deckhand")
            } icon: {
                Image(systemName: "shippingbox.fill")
                    .foregroundStyle(.tint)
            }
        } description: {
            Text("Coming soon to Apple Watch.")
        }
    }
}

#Preview {
    ContentView()
}
