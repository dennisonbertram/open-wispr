import OpenWisprKit
import SwiftUI

@main
struct OpenWisprMobileApp: App {
    @State private var model = Result { try DatabaseManager() }.map { AppModel(database: $0) }

    var body: some Scene {
        WindowGroup {
            switch model {
            case let .success(model): RootView(model: model)
            case .failure:
                ContentUnavailableView(
                    "OpenWispr could not open its data", systemImage: "exclamationmark.triangle",
                    description: Text("Nothing was deleted. Restart your iPhone and open OpenWispr again.")
                )
            }
        }
    }
}
