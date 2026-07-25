import SwiftUI

// MARK: - App Entry Point

@main
struct PluginizerApp: App {
    @StateObject private var library = PluginLibraryViewModel()

    var body: some Scene {
        // Main document window
        WindowGroup(id: "main") {
            MainContentView()
                .environmentObject(library)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear {
                    library.attachObserver()
                    // MenuBarExtra scene changes the activation policy to
                    // .accessory, which prevents any window from becoming
                    // key — keyboard input falls through to other apps.
                    // Reset to .regular so keyboard events reach us.
                    DispatchQueue.main.async {
                        NSApp.setActivationPolicy(.regular)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
                .task { await library.scan() }
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Rescan Plugins") {
                    Task { await library.scan() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Menu("Apply Profile") {
                    let profiles = library.profileNames
                    if profiles.isEmpty {
                        Text("No profiles saved")
                    } else {
                        ForEach(profiles, id: \.self) { name in
                            Button(name) {
                                library.applyProfile(named: name)
                            }
                        }
                    }
                }
            }
        }

        // Menu bar quick-toggle
        PluginizerMenuBarExtra()
            .environmentObject(library)
    }
}

// MARK: - Menu Bar Extra Scene

struct PluginizerMenuBarExtra: Scene {
    @EnvironmentObject private var library: PluginLibraryViewModel

    var body: some Scene {
        MenuBarExtra("Pluginizer", systemImage: "rectangle.3.group.bubble.left") {
            MenuBarContentView(library: library)
        }
    }
}
