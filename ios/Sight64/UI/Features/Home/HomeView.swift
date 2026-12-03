import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import Sight64Core

/// Supplied by the iOS app target, which links Meta's SDK. The package UI
/// never imports the SDK directly.
@MainActor
public protocol GlassesIntegration: AnyObject {
    var isSDKLinked: Bool { get }
    var statusText: String { get }
    var capabilities: WearableCapabilities? { get }
    var registrationDescription: String { get }
    func register() async
    func unregister() async
    func makeSource(simulated: Bool) async throws -> any CameraFrameSource
    var inputAdapter: (any WearableInputAdapter)? { get }
    /// Mock Device Kit controls (pair, power, don, disconnect, battery, thermal…).
    func mockControls() -> [MockControl]
}

public struct MockControl: Identifiable {
    public let id = UUID()
    public var title: String
    public var systemImage: String
    public var run: @MainActor () async -> Void
    public init(_ title: String, systemImage: String, run: @escaping @MainActor () async -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.run = run
    }
}

public struct HomeView: View {
    @Bindable var session: SessionController
    var glasses: GlassesIntegration?
    var openSession: () -> Void
    @State private var photoItem: PhotosPickerItem?
    @State private var importingVideo = false
    @State private var importingPhotoFile = false
    @State private var starting = false

    public init(session: SessionController, glasses: GlassesIntegration?, openSession: @escaping () -> Void) {
        self.session = session
        self.glasses = glasses
        self.openSession = openSession
    }

    public var body: some View {
        AdaptiveScroll {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    LogoMark(size: 40)
                    Wordmark(size: 34)
                    Spacer()
                    engineBadge
                }
                .padding(.top, 8)

                Text("Point a camera at a real board. sight64 reads the position, checks it against the rules, and tells you Stockfish's move.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                sourcePicker
                practiceRow
                recentSessions
                fairPlay
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                startButton
                Button("Analyze a position by hand") {
                    Task { await session.stopSource() }
                    try? session.setManualPosition(session.game.currentPosition)
                    openSession()
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
        }
        .onChange(of: photoItem) {
            guard let item = photoItem else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = ImageLoading.loadOriented(data: data) {
                    await session.importPhoto(img)
                    openSession()
                }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $importingVideo, allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie]) { result in
            guard case .success(let url) = result else { return }
            Task {
                let access = url.startAccessingSecurityScopedResource()
                let local = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: local)
                try? FileManager.default.copyItem(at: url, to: local)
                if access { url.stopAccessingSecurityScopedResource() }
                await session.startSource(VideoFrameSource(url: local))
                openSession()
            }
        }
        .fileImporter(isPresented: $importingPhotoFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let img = ImageLoading.loadOriented(url: url) {
                Task { await session.importPhoto(img); openSession() }
            }
        }
    }

    private var engineBadge: some View {
        let s = session.coordinator.status
        let ok: Bool = { if case .failed = s { false } else if case .engineStarting = s { false } else { true } }()
        return Label(session.coordinator.engineName ?? "Stockfish", systemImage: ok ? "checkmark.seal" : "hourglass")
            .font(.caption.weight(.semibold))
            .foregroundStyle(ok ? Color.secondary : Theme.warning)
            .lineLimit(1)
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Camera").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(CameraSourceKind.allCases) { kind in
                    sourceCard(kind)
                }
            }
        }
    }

    private func available(_ kind: CameraSourceKind) -> (Bool, String) {
        switch kind {
        case .iPhoneCamera:
            #if os(iOS)
            return (true, "Rear camera")
            #else
            return (true, "This Mac's camera")
            #endif
        case .photo: return (true, "Import a picture")
        case .recordedVideo: return (true, "Import a recording")
        case .metaGlasses:
            guard let g = glasses, g.isSDKLinked else { return (false, "Needs the iOS app") }
            return (true, g.statusText)
        case .mockMetaGlasses:
            guard let g = glasses, g.isSDKLinked else { return (false, "Needs the iOS app") }
            return (true, "Meta Mock Device Kit")
        }
    }

    private func sourceCard(_ kind: CameraSourceKind) -> some View {
        let (ok, detail) = available(kind)
        let selected = session.settings.preferredSource == kind
        return Button {
            session.settings.preferredSource = kind
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: kind.systemImage).font(.title2)
                Text(kind.displayName).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .padding(12)
            .background(selected ? Theme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? Theme.accent : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
            .opacity(ok ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!ok)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var startButton: some View {
        switch session.settings.preferredSource {
        case .photo:
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Choose photo", systemImage: "photo")
            }
            .buttonStyle(PrimaryButtonStyle())
            #if os(macOS)
            Button("Open image file…") { importingPhotoFile = true }.font(.callout)
            #endif
        case .recordedVideo:
            Button { importingVideo = true } label: { Label("Choose video", systemImage: "film") }
                .buttonStyle(PrimaryButtonStyle())
        case .iPhoneCamera:
            Button {
                Task {
                    await session.startSource(IPhoneCameraSource(resolution: session.settings.cameraResolution))
                    openSession()
                }
            } label: { Label("Start analysis", systemImage: "camera.viewfinder") }
                .buttonStyle(PrimaryButtonStyle())
        case .metaGlasses, .mockMetaGlasses:
            Button {
                guard let glasses else { return }
                starting = true
                Task {
                    defer { starting = false }
                    do {
                        let src = try await glasses.makeSource(simulated: session.settings.preferredSource == .mockMetaGlasses)
                        await session.startSource(src)
                        openSession()
                    } catch {
                        session.errorMessage = error.localizedDescription
                    }
                }
            } label: { Label(starting ? "Connecting…" : "Start with glasses", systemImage: "eyeglasses") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(glasses == nil || starting)
        }
    }

    private var practiceRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mode").font(.headline)
            ChipPicker(AnalysisTrigger.allCases.map { ($0, $0.title) }, selection: $session.settings.trigger)
            ChipPicker(AnalysisProfile.allCases.filter { $0 != .review }.map { ($0, $0.title) }, selection: $session.settings.profile)
        }
    }

    @ViewBuilder
    private var recentSessions: some View {
        if !session.savedSessions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent sessions").font(.headline)
                ForEach(session.savedSessions.prefix(4)) { s in
                    Button {
                        session.loadSession(s)
                        openSession()
                    } label: {
                        HStack {
                            Image(systemName: s.source.systemImage).foregroundStyle(.secondary).frame(width: 26)
                            VStack(alignment: .leading) {
                                Text(s.title).font(.subheadline.weight(.semibold))
                                Text(s.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .padding(12)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var fairPlay: some View {
        Label("For study, practice and agreed engine-assisted games. Don't use sight64 where engine help isn't allowed.",
              systemImage: "hand.raised")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
