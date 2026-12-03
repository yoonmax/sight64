import SwiftUI
import Sight64Core
import Sight64UI
#if canImport(MWDATCore)
import MWDATCore
#endif

@main
struct Sight64App: App {
    @State private var session = SessionController()
    #if canImport(MWDATCore)
    @State private var glasses: MetaSessionManager?
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if canImport(MWDATCore)
        do { try Wearables.configure() } catch { print("Wearables SDK configuration failed: \(error)") }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            content
                .onOpenURL { url in
                    #if canImport(MWDATCore)
                    Task { await glasses?.handle(url: url) }
                    #endif
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .background else { return }
                    // Camera sessions never run silently in the background.
                    Task { await session.stopSource() }
                    #if canImport(MWDATCore)
                    glasses?.endSession()
                    #endif
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        #if canImport(MWDATCore)
        RootView(session: session, glasses: glasses)
            .task {
                if glasses == nil {
                    let manager = MetaSessionManager()
                    manager.enableExperimentalInputs = session.settings.enableExperimentalInputs
                    manager.streamQuality = session.settings.glassesStreamQuality
                    if let adapter = manager.inputAdapter { session.router.attach(adapter) }
                    glasses = manager
                }
            }
            .onChange(of: session.settings) { _, s in
                glasses?.enableExperimentalInputs = s.enableExperimentalInputs
                glasses?.streamQuality = s.glassesStreamQuality
            }
        #else
        RootView(session: session, glasses: nil)
        #endif
    }
}
