import SwiftUI
import KeyFlowEngine

@main
struct KeyFlowApp: App {
    @StateObject private var settingsStore = KeyFlowSettingsStore.shared
    @StateObject private var clipboardStore = ClipboardStore.shared
    @StateObject private var hideMyEmailStore = HideMyEmailStore.shared
    @StateObject private var snippetStore = TextSnippetStore.shared
    @StateObject private var autofillStore = AutoFillProfileStore.shared

    var body: some Scene {
        WindowGroup {
            ContentRootView()
                .environmentObject(settingsStore)
                .environmentObject(clipboardStore)
                .environmentObject(hideMyEmailStore)
                .environmentObject(snippetStore)
                .environmentObject(autofillStore)
                .onOpenURL { url in
                    handleShortcutURL(url)
                }
        }
    }

    /// Supports iOS Shortcuts automations:
    /// - `keyflow://nowplaying?title=Like+I'm+Gonna+Lose+You+(feat.+John+Legend)&artist=Meghan+Trainor`
    /// - `keyflow://otp?code=482910`
    private func handleShortcutURL(_ url: URL) {
        guard url.scheme?.lowercased() == "keyflow",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return
        }
        let params = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name.lowercased(), v)
        })

        switch url.host?.lowercased() {
        case "nowplaying":
            if let title = params["title"], !title.isEmpty {
                NowPlayingCleaner.shared.saveExternalTrack(
                    title: title,
                    artist: params["artist"] ?? "",
                    source: params["source"] ?? "iOS Shortcut"
                )
            }
        case "otp":
            if let code = params["code"], !code.isEmpty {
                clipboardStore.storeExternalOTP(code)
            }
        default:
            break
        }
    }
}

struct ContentRootView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "keyboard") }
            TypingSettingsView()
                .tabItem { Label("Typing", systemImage: "text.cursor") }
            KeyboardSettingsView()
                .tabItem { Label("Keyboard", systemImage: "paintbrush") }
            AutoFillSettingsView()
                .tabItem { Label("AutoFill", systemImage: "person.text.rectangle") }
            MoreView()
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
        }
    }
}
