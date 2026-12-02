import SwiftUI

@main
struct WorkbenchApp: App {
    @AppStorage("appearance") var appearance = "System"
    var body: some Scene {
        WindowGroup {
            WorkbenchView().preferredColorScheme(appearance == "Light" ? .light : appearance == "Dark" ? .dark : nil)
        }
    }
}
