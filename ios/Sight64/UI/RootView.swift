import SwiftUI
import Sight64Core

/// Top-level navigation: Home, Session, History, Settings.
public struct RootView: View {
    @Bindable var session: SessionController
    var glasses: GlassesIntegration?
    @State private var tab: Tab = .home
    @State private var showSplash = true

    enum Tab: Hashable { case home, session, history, settings }

    public init(session: SessionController, glasses: GlassesIntegration? = nil) {
        self.session = session
        self.glasses = glasses
    }

    public var body: some View {
        ZStack {
            TabView(selection: $tab) {
                HomeView(session: session, glasses: glasses) { tab = .session }
                    .tabItem { Label("Home", systemImage: "house") }
                    .tag(Tab.home)
                SessionView(session: session)
                    .tabItem { Label("Analyze", systemImage: "viewfinder") }
                    .tag(Tab.session)
                HistoryView(session: session)
                    .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                    .tag(Tab.history)
                NavigationStack { SettingsView(session: session, glasses: glasses) }
                    .tabItem { Label("Settings", systemImage: "gearshape") }
                    .tag(Tab.settings)
            }
            .tint(Theme.accent)
            if showSplash {
                SplashView().transition(.opacity)
            }
        }
        .task {
            await session.start()
            withAnimation(.easeOut(duration: 0.3)) { showSplash = false }
        }
        .alert("Something went wrong", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("OK") { session.errorMessage = nil }
        } message: {
            Text(session.errorMessage ?? "")
        }
    }
}

struct SplashView: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.background).ignoresSafeArea()
            VStack(spacing: 14) {
                LogoMark(size: 64)
                Wordmark(size: 40)
                ProgressView().padding(.top, 8)
            }
        }
    }
}
