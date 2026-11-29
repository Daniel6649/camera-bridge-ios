import Combine
import CryptoKit
import SwiftUI
import UIKit

#if CAMERA_BRIDGE_PC_SETUP
private struct PCSetupRelease: Decodable {
    let version: String
    let sha256: String
    static let filename = "CameraBridge-Receiver-Setup.zip"
    static var bundledInstaller: URL? {
        Bundle.main.url(forResource: "CameraBridge-Receiver-Setup", withExtension: "zip")
    }

    static var manifestURL: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "PCSetupManifestURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func load(from url: URL) async throws -> Self {
        let (data, response) = try await URLSession.shared.data(from: url)
        try verify(response, against: url)
        let release = try JSONDecoder().decode(Self.self, from: data)
        guard !release.version.isEmpty, release.version.count <= 40,
              release.sha256.count == 64, release.sha256.utf8.allSatisfy({
                  (48...57).contains($0) || (97...102).contains($0)
              }) else { throw URLError(.cannotParseResponse) }
        return release
    }

    static func verify(_ response: URLResponse, against url: URL) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == url.host,
              http.url?.port == url.port else { throw URLError(.badServerResponse) }
    }

    static func download(_ release: Self, from url: URL) async throws {
        let (temporary, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try verify(response, against: url)
        let input = try FileHandle(forReadingFrom: temporary)
        defer { try? input.close() }
        var hasher = SHA256()
        while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: bytes)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256 else { throw URLError(.cannotDecodeContentData) }
        try store(temporary)
    }

    static func store(_ source: URL, copy: Bool = false) throws {
        let destination = try sharedFile()
        let files = FileManager.default
        let candidate = copy ? destination.deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString) : source
        if copy { try files.copyItem(at: source, to: candidate) }
        defer { if copy { try? files.removeItem(at: candidate) } }
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: candidate)
        } else {
            try files.moveItem(at: candidate, to: destination)
        }
    }

    static func sharedFile() throws -> URL {
        try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true).appendingPathComponent(filename)
    }
}

struct PCSetupRoot<Content: View>: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("pcSetupNextPrompt") private var nextPrompt = 0.0
    @State private var receiverSeen = false
    @State private var askToInstall = false
    @State private var showSetup = false
    let content: Content

    var body: some View {
        content
            .task(id: scenePhase) {
                guard scenePhase == .active, !receiverSeen,
                      Date().timeIntervalSince1970 >= nextPrompt else { return }
                do { try await Task.sleep(nanoseconds: 12_000_000_000) }
                catch { return }
                guard !receiverSeen, !showSetup else { return }
                nextPrompt = Date().addingTimeInterval(86_400).timeIntervalSince1970
                askToInstall = true
            }
            .onReceive(NotificationCenter.default.publisher(for: IVCamTransport.desktopReady)
                .receive(on: DispatchQueue.main)) { _ in
                receiverSeen = true
                askToInstall = false
            }
            .onReceive(NotificationCenter.default.publisher(for: PCSetupButton.open)) { _ in
                showSetup = true
            }
            .alert("App auf PC installieren?", isPresented: $askToInstall) {
                Button("Installationshilfe öffnen") {
                    DispatchQueue.main.async { showSetup = true }
                }
                Button("Später", role: .cancel) {}
            } message: {
                Text("Der Windows-Receiver hat noch nicht geantwortet. Falls er bereits installiert ist, öffne ihn am PC.")
            }
            .sheet(isPresented: $showSetup) { PCSetupSheet() }
    }
}

struct PCSetupButton: View {
    static let open = Notification.Name("CameraBridge.OpenPCSetup")

    var body: some View {
        Button("Windows-Receiver einrichten") {
            NotificationCenter.default.post(name: Self.open, object: nil)
        }
    }
}

private struct PCSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var release: PCSetupRelease?
    @State private var message = ""
    @State private var downloaded = false
    @State private var loading = false
    @State private var downloadTask: Task<Void, Never>?

    var body: some View {
        NavigationView {
            List {
                Section("Web-Download") {
                    if let manifest = PCSetupRelease.manifestURL {
                        let installer = manifest.deletingLastPathComponent().appendingPathComponent(PCSetupRelease.filename)
                        if let release {
                            Text("Windows-Version \(release.version)")
                            Button("Downloadlink teilen") {
                                share(installer)
                            }
                            Button("Downloadlink kopieren") {
                                UIPasteboard.general.url = installer
                                message = "Link kopiert. Öffne ihn am Windows-PC."
                            }
                        } else {
                            Button("Download erneut prüfen") {
                                downloadTask = Task { await loadRelease() }
                            }
                            .disabled(loading)
                        }
                        Text("Öffne den Link am PC, entpacke die ZIP und starte Installieren.cmd.")
                    } else {
                        Text("Für diesen App-Build ist kein Downloadserver eingerichtet.")
                    }
                }
                Section("Über USB-Kabel") {
                    if let bundled = PCSetupRelease.bundledInstaller {
                        Button("Mitgeliefertes Installationspaket bereitstellen") {
                            downloadTask = Task { await prepareUSB {
                                try PCSetupRelease.store(bundled, copy: true)
                            } }
                        }
                        .disabled(loading)
                    } else if let release, let manifest = PCSetupRelease.manifestURL {
                        let installer = manifest.deletingLastPathComponent().appendingPathComponent(PCSetupRelease.filename)
                        Button("Installationspaket auf das iPhone laden") {
                            downloadTask = Task { await prepareUSB {
                                try await PCSetupRelease.download(release, from: installer)
                            } }
                        }
                        .disabled(loading)
                    }
                    if PCSetupRelease.bundledInstaller == nil && PCSetupRelease.manifestURL == nil && !downloaded {
                        Text("Dieses App-Paket enthält keinen Windows-Installer.")
                    }
                    if downloaded {
                        Text("Paket bereit. Wähle am PC in Apple Devices das iPhone und dann Dateien → Camera Bridge. Speichere die ZIP auf dem PC, entpacke sie und starte Installieren.cmd.")
                        Button("Paket vom iPhone entfernen", role: .destructive) {
                            do {
                                try FileManager.default.removeItem(at: PCSetupRelease.sharedFile())
                                downloaded = false
                                message = ""
                            } catch { message = "Paket konnte nicht entfernt werden." }
                        }
                        .disabled(loading)
                    }
                }
                if loading { ProgressView() }
                if !message.isEmpty { Text(message) }
            }
            .navigationTitle("Windows-Receiver")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .task {
            if let file = try? PCSetupRelease.sharedFile() {
                downloaded = FileManager.default.fileExists(atPath: file.path)
            }
            await loadRelease()
        }
        .onDisappear { downloadTask?.cancel() }
    }

    @MainActor private func share(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = presenter.view
        activity.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                                                    y: presenter.view.bounds.midY,
                                                                    width: 1, height: 1)
        presenter.present(activity, animated: true)
    }

    @MainActor private func loadRelease() async {
        guard let manifest = PCSetupRelease.manifestURL, !loading else { return }
        loading = true
        message = ""
        defer { loading = false }
        do { release = try await PCSetupRelease.load(from: manifest) }
        catch { if !Task.isCancelled { message = "Der Downloadserver ist gerade nicht erreichbar." } }
    }

    @MainActor private func prepareUSB(_ prepare: () async throws -> Void) async {
        guard !loading else { return }
        loading = true
        message = ""
        defer { loading = false }
        do {
            try await prepare()
            downloaded = true
        } catch {
            if !Task.isCancelled {
                message = "Das Installationspaket konnte nicht heruntergeladen oder geprüft werden."
            }
        }
    }
}
#endif
