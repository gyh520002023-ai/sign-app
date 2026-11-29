import SwiftUI

@main
struct SignAppApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            AppsView()
                .tabItem {
                    Image(systemName: "app.badge")
                    Text("应用")
                }
            CertsView()
                .tabItem {
                    Image(systemName: "person.badge.key")
                    Text("证书")
                }
            SettingsView()
                .tabItem {
                    Image(systemName: "gearshape")
                    Text("设置")
                }
        }
    }
}
