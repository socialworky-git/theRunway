import SwiftUI

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 760, minHeight: 460)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1000, height: 780)
    }
}
