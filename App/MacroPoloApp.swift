import SwiftUI

// The app is the Baseline website in a full-screen web view, plus the parts a website can't do:
// reading Apple Health and sending it to the site's /api/health every time the app opens
// (and in the background when Health has new sleep).
@main
struct MacroPoloApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var sync = HealthSync.shared

    init() { HealthSync.shared.startBackgroundDelivery() }

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .top) {
                Color(red: 0.043, green: 0.122, blue: 0.294).ignoresSafeArea()
                SiteView(url: HealthSync.site) { token in
                    sync.token = token
                    SharedToken.save(token)   // lets the recording add-on send pictures
                    Task { await sync.run(reason: .appOpened) }
                }
                .ignoresSafeArea()   // the page pads itself for the notch and home indicator
                if let note = sync.note {
                    Text(note)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onTapGesture { sync.note = nil }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: sync.note)
        }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await sync.run(reason: .appOpened) } }
        }
    }
}
