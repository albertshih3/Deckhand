import SwiftUI
import DeckhandKit

@main
struct DeckhandApp: App {
    @State private var model = AppModel.make()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.actions)
                .environment(model.favorites)
        }
    }
}
