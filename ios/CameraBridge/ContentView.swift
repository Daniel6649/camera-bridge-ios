import AVFoundation
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
@MainActor
final class CameraModel: ObservableObject {
    @Published var bitrateMode = "custom"
    @Published var resolution = CaptureResolution.hd720
    @Published var fps = 30
    @Published var bitrateMbps = 3.0 {
        didSet {
            if bitrateMode == "custom" && bitrateMbps.isFinite && (0.5...50).contains(bitrateMbps) {
                UserDefaults.standard.set(bitrateMbps, forKey: "customBitrateMbps")
            }
        }
    }
    @Published var availableResolutions: [CaptureResolution] = [.hd720]
    @Published var availableFPS = [30]
    @Published var configuring = false
    @Published private(set) var zoom = 1.0
    @Published var minimumZoom = 1.0
    @Published var maximumZoom = 1.0
    @Published var frontCamera = false
    @Published private(set) var torch = false
    @Published private(set) var torchAvailable = false
    @Published var status = "Bereit."
    @Published var running = false
    @Published var desktopHost = ""
    @Published private(set) var connectionMode = BridgeConnection.usb
    @Published private(set) var wifiRequested = false
    @Published var networkStatus = "USB wird nach dem Kamerastart bereitgestellt."
    @Published var capturedFrames: UInt64 = 0
    @Published var encodedFrames: UInt64 = 0
    @Published var encodedBytes: UInt64 = 0
    let pipeline = CameraPipeline()
    init() {
        let saved = UserDefaults.standard
        connectionMode = saved.string(forKey: "connectionMode").flatMap(BridgeConnection.init(rawValue:)) ?? .usb
        desktopHost = saved.string(forKey: "desktopHost") ?? ""
        if connectionMode == .wifi { networkStatus = "WLAN ist getrennt." }
        resolution = saved.string(forKey: "captureResolution").flatMap(CaptureResolution.init(rawValue:)) ?? .hd720
        fps = saved.object(forKey: "captureFPS") == nil ? 30 : saved.integer(forKey: "captureFPS")
        let bitrate = saved.object(forKey: "captureBitrateMbps") == nil ? 3.0 : saved.double(forKey: "captureBitrateMbps")
        bitrateMbps = bitrate.isFinite ? min(50, max(0.5, bitrate)) : 3.0
        let savedMode = saved.string(forKey: "captureBitrateMode")
        if savedMode == "custom" || (savedMode.flatMap { Self.bitratePresets[$0] } == bitrateMbps) {
            bitrateMode = savedMode ?? "custom"
        } else {
            bitrateMode = Self.bitratePresets.first(where: { $0.value == bitrateMbps })?.key ?? "custom"
        }
        let savedZoom = saved.object(forKey: "captureZoom") == nil ? 1.0 : saved.double(forKey: "captureZoom")
        zoom = savedZoom.isFinite && savedZoom >= 1 ? savedZoom : 1
        refreshFormats()
        UIDevice.current.isBatteryMonitoringEnabled = true
        pipeline.onStatus = { [weak self] message, active in
            Task { @MainActor [weak self] in
                self?.status = message
                self?.running = active
                self?.configuring = false
                if !active {
                    self?.wifiRequested = false
                    self?.networkStatus = "Verbindung getrennt."
                    self?.torch = false
                    self?.torchAvailable = false
                }
            }
        }
        pipeline.onProgress = { [weak self] frames, bytes in
            Task { @MainActor [weak self] in
                self?.encodedFrames = frames
                self?.encodedBytes = bytes
            }
        }
        pipeline.onCaptureProgress = { [weak self] frames in
            Task { @MainActor [weak self] in self?.capturedFrames = frames }
        }
        pipeline.onNetworkStatus = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.running, self.transmissionRequested else { return }
                self.networkStatus = message
            }
        }
        pipeline.onZoom = { [weak self] factor, minimum, maximum in
            Task { @MainActor [weak self] in
                self?.minimumZoom = minimum
                self?.maximumZoom = maximum
                self?.zoom = factor
                UserDefaults.standard.set(factor, forKey: "captureZoom")
            }
        }
        pipeline.onTorch = { [weak self] enabled, available in
            Task { @MainActor [weak self] in
                self?.torch = enabled
                self?.torchAvailable = available
            }
        }
        pipeline.onConfiguration = { [weak self] resolution, fps, bitrate in
            Task { @MainActor [weak self] in
                self?.resolution = resolution
                self?.fps = fps
                if self?.bitrateMbps != Double(bitrate) / 1_000_000 {
                    self?.bitrateMode = Self.bitratePresets.first(where: { $0.value == Double(bitrate) / 1_000_000 })?.key ?? "custom"
                }
                self?.bitrateMbps = Double(bitrate) / 1_000_000
                let saved = UserDefaults.standard
                saved.set(resolution.rawValue, forKey: "captureResolution")
                saved.set(fps, forKey: "captureFPS")
                saved.set(Double(bitrate) / 1_000_000, forKey: "captureBitrateMbps")
                saved.set(self?.bitrateMode, forKey: "captureBitrateMode")
            }
        }
    }
    static let bitratePresets: [String: Double] = ["low": 3, "medium": 10, "high": 25]
    func selectBitrate(_ mode: String) {
        guard mode == "custom" || Self.bitratePresets[mode] != nil else { return }
        let saved = UserDefaults.standard
        let previousValue = bitrateMbps
        bitrateMode = mode
        if let value = Self.bitratePresets[mode] {
            bitrateMbps = value
        } else {
            let value = saved.object(forKey: "customBitrateMbps") == nil ? previousValue : saved.double(forKey: "customBitrateMbps")
            bitrateMbps = value.isFinite ? min(50, max(0.5, value)) : previousValue
        }
        saved.set(mode, forKey: "captureBitrateMode")
    }
    func refreshFormats() {
        availableResolutions = CaptureResolution.allCases.filter {
            !CameraPipeline.supportedFrameRates(resolution: $0, frontCamera: frontCamera).isEmpty
        }
        if !availableResolutions.contains(resolution), let fallback = availableResolutions.first {
            resolution = availableResolutions.contains(.hd720) ? .hd720 : fallback
        }
        availableFPS = CameraPipeline.supportedFrameRates(resolution: resolution, frontCamera: frontCamera)
        if !availableFPS.contains(fps) { fps = availableFPS.contains(30) ? 30 : availableFPS.first ?? 30 }
    }
    var transmissionRequested: Bool { connectionMode == .usb || wifiRequested }
    var pcAddress: String { desktopHost.trimmingCharacters(in: .whitespacesAndNewlines) }
    var validPCAddress: Bool { pcAddress.isEmpty || IVCamTransport.isValidPCAddress(pcAddress) }

    func selectConnection(_ mode: BridgeConnection) {
        guard connectionMode != mode, !configuring else { return }
        connectionMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "connectionMode")
        wifiRequested = false
        if running { updateConnection() }
        else { networkStatus = "Verbindung getrennt." }
    }

    func toggleWiFi() {
        guard connectionMode == .wifi, !configuring else { return }
        if !wifiRequested {
            guard validPCAddress, !availableFPS.isEmpty else { return }
            desktopHost = pcAddress
            UserDefaults.standard.set(desktopHost, forKey: "desktopHost")
        }
        wifiRequested.toggle()
        if running { updateConnection() }
        else if wifiRequested { start() }
    }

    private func updateConnection() {
        if connectionMode == .usb {
            networkStatus = "USB wird vorbereitet …"
            pipeline.setConnection(.usb)
        } else if wifiRequested {
            networkStatus = pcAddress.isEmpty ? "Suche PC im WLAN …" : "Verbinde mit \(pcAddress) …"
            pipeline.setConnection(.wifi, host: pcAddress)
        } else {
            // Wi-Fi requires a fresh tap after launch, stop, or backgrounding.
            networkStatus = "WLAN ist getrennt."
            pipeline.setConnection(nil)
        }
    }

    func start(replaceCurrent: Bool = false) {
        refreshFormats()
        guard !availableFPS.isEmpty else { status = "Die gewählte Kamera bietet kein unterstütztes Videoformat an."; return }
        let saved = UserDefaults.standard
        saved.set(resolution.rawValue, forKey: "captureResolution")
        saved.set(fps, forKey: "captureFPS")
        saved.set(bitrateMbps, forKey: "captureBitrateMbps")
        configuring = true
        running = true // Locks configuration while permission/configuration is pending.
        if !replaceCurrent { updateConnection() }
        status = "Kamerazugriff wird angefragt…"
        let device = UIDevice.current
        pipeline.setBattery(percent: Int(max(0, device.batteryLevel) * 100),
            charging: device.batteryState == .charging || device.batteryState == .full)
        torch = false
        pipeline.start(resolution: resolution, fps: fps, bitrate: Int((bitrateMbps * 1_000_000).rounded()), zoom: zoom, frontCamera: frontCamera, replaceCurrent: replaceCurrent)
    }
    func stop() { wifiRequested = false; torch = false; pipeline.stop() }
    func setTorch(_ enabled: Bool) { pipeline.setTorch(enabled) }
    func setZoom(_ factor: Double) { pipeline.setZoom(factor) }
}
struct ContentView: View {
    @StateObject private var model = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("automaticCameraStart") private var automaticStart = true
    @AppStorage("automaticBlackScreen") private var automaticBlackScreen = true
    @State private var standby = false
    @State private var brightness: CGFloat?
    @State private var lastActivity = Date()
    @FocusState private var editingAddress: Bool
    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { geometry in
                let landscape = geometry.size.width > geometry.size.height && !dynamicTypeSize.isAccessibilitySize
                VStack(alignment: .leading, spacing: landscape ? 8 : 12) {
                    header(compact: landscape)
                    if landscape {
                        HStack(alignment: .top, spacing: 12) {
                            ScrollView {
                                previewColumn(height: max(100, geometry.size.height - 120))
                            }
                            .frame(width: (geometry.size.width - 36) * 0.44)
                            ScrollView { settings }
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 12) {
                                previewColumn(height: dynamicTypeSize.isAccessibilitySize ? 110 : min(220, max(140, geometry.size.height * 0.29)))
                                settings
                            }
                        }
                    }
                }
                .padding(landscape ? 12 : 16)
            }
            .safeAreaInset(edge: .bottom) {
                actionBar { destination in
                    withAnimation { proxy.scrollTo(destination, anchor: .top) }
                }
            }
        }
        .background(BridgeBrand.background.ignoresSafeArea())
        .foregroundColor(BridgeBrand.foreground)
        .accentColor(BridgeBrand.primary)
        .preferredColorScheme(.dark)
        .background(TouchActivityObserver { lastActivity = Date() }.allowsHitTesting(false))
        .overlay {
            if standby {
                Color.black.ignoresSafeArea().contentShape(Rectangle())
                    .onTapGesture { wake() }
                    .accessibilityLabel("Bildschirm aufwecken")
                    .accessibilityAddTraits(.isButton)
            }
        }
        .task {
            if automaticStart && !model.running { model.start() }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
                if automaticBlackScreen && model.running && model.transmissionRequested && !model.configuring && scenePhase == .active && Date().timeIntervalSince(lastActivity) >= 30 { sleepScreen() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            if automaticStart && scenePhase == .active && !model.running && UIDevice.current.batteryState != .unplugged { model.start() }
        }
        .onChange(of: automaticStart) { enabled in
            if enabled && scenePhase == .active && !model.running { model.start() }
        }
        .onChange(of: automaticBlackScreen) { _ in wake() }
        .onChange(of: model.running) { running in
            UIApplication.shared.isIdleTimerDisabled = running && scenePhase == .active
            wake()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background { wake(); model.stop(); UIApplication.shared.isIdleTimerDisabled = false }
            if phase == .active {
                wake()
                if automaticStart && !model.running { model.start() }
                UIApplication.shared.isIdleTimerDisabled = model.running
            }
        }
        .onDisappear { wake(); UIApplication.shared.isIdleTimerDisabled = false }
    }
    private var settings: some View {
        VStack(spacing: 14) {
            connectionCard
            videoCard.id("video")
            zoomCard.id("zoom")
            cameraCard
            startupCard
            diagnosticsCard
        }.padding(.bottom, 8)
    }
    private func sleepScreen() {
        guard !standby, model.running else { return }
        brightness = UIScreen.main.brightness
        UIScreen.main.brightness = 0
        standby = true
    }
    private func wake() {
        if let saved = brightness { UIScreen.main.brightness = saved }
        brightness = nil
        standby = false
        lastActivity = Date()
    }
    private var startupCard: some View {
        BridgeCard("Start & Bildschirm", symbol: "power") {
            BridgeChoice("Kamerastart", selection: $automaticStart,
                         options: [("Automatisch", true), ("Manuell", false)])
            if automaticStart { hint("Die Kamera startet beim Öffnen und beim Anschließen. WLAN separat verbinden.") }
            Toggle("Nach 30 Sekunden abdunkeln", isOn: $automaticBlackScreen).tint(BridgeBrand.primary)
            Button("Bildschirm abdunkeln") { sleepScreen() }
                .buttonStyle(BridgeButtonStyle(primary: false)).disabled(!model.running)
            hint("Antippen weckt den Bildschirm. Die Seitentaste unterbricht die Kamera.")
            #if CAMERA_BRIDGE_PC_SETUP
            PCSetupButton().buttonStyle(BridgeButtonStyle(primary: false))
            #endif
        }
    }
    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Image("BrandLogo").resizable().scaledToFit().frame(width: compact ? 28 : 36, height: compact ? 28 : 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Camera Bridge").font(.headline)
                if !compact && !dynamicTypeSize.isAccessibilitySize {
                    Text("IPHONE CAMERA").font(.caption2.weight(.medium)).tracking(2)
                        .foregroundColor(BridgeBrand.secondary)
                }
            }
            Spacer()
            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").font(.caption2)
                .foregroundColor(BridgeBrand.secondary)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(BridgeBrand.line))
        }
    }
    private func previewColumn(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CameraPreview(previewLayer: model.pipeline.previewLayer, enabled: !standby)
                .frame(maxWidth: .infinity).frame(height: height)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(BridgeBrand.line))
                .accessibilityLabel("Kameravorschau")
            VStack(alignment: .leading, spacing: 6) {
                Text(model.status).font(.subheadline.weight(.medium))
                if !model.wifiRequested { hint(model.networkStatus) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
    private var connectionCard: some View {
        BridgeCard("Verbindung", symbol: model.connectionMode == .wifi ? "wifi" : "cable.connector") {
            BridgeChoice("Verbindung", selection: Binding(get: { model.connectionMode }, set: { model.selectConnection($0) }),
                         options: BridgeConnection.allCases.map { ($0.rawValue, $0) })
                .disabled(model.configuring)
            if model.connectionMode == .usb {
                hint("USB verbinden und dem Computer vertrauen.")
            } else {
                wifiControls
            }
        }
    }
    @ViewBuilder private var wifiControls: some View {
        if model.wifiRequested {
            hint(model.networkStatus)
            Button("WLAN trennen") { model.toggleWiFi() }
                .buttonStyle(BridgeButtonStyle(primary: false, fillsWidth: true))
                .disabled(model.configuring)
        } else {
            hint("Am PC „iPhone WLAN“ wählen. Beide Geräte müssen im selben Netz sein. „Lokales Netzwerk“ auf dem iPhone erlauben.")
            TextField("PC-IP (leer für automatische Suche)", text: $model.desktopHost)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
                .focused($editingAddress)
                .submitLabel(.done).onSubmit { editingAddress = false }
                .padding(10).background(BridgeBrand.background)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("IPv4-Adresse des PCs, leer für automatische Suche")
            if !model.validPCAddress {
                hint("Die IPv4-Adresse vom PC ohne Port eingeben, z. B. 192.168.1.23.")
            }
            hint("Video wird unverschlüsselt übertragen. Nur in vertrauten Netzen verbinden.")
            Button(model.pcAddress.isEmpty ? "PC suchen und verbinden" : "Mit PC verbinden") {
                editingAddress = false
                model.toggleWiFi()
            }
            .buttonStyle(BridgeButtonStyle(primary: true, fillsWidth: true))
            .disabled(model.configuring || !model.validPCAddress || model.availableFPS.isEmpty)
        }
    }
    private var videoCard: some View {
        BridgeCard("Videoformat", symbol: "slider.horizontal.3") {
            VStack(spacing: 0) {
                HStack {
                    Text("Auflösung")
                    Spacer()
                    Picker("Auflösung", selection: $model.resolution) {
                        ForEach(model.availableResolutions) { resolution in
                            Text(resolution.rawValue).tag(resolution)
                        }
                    }.labelsHidden().frame(minHeight: 44)
                }
                HStack {
                    Text("Bildrate")
                    Spacer()
                    Picker("Bildrate", selection: $model.fps) {
                        ForEach(model.availableFPS, id: \.self) { fps in Text("\(fps) FPS").tag(fps) }
                    }.labelsHidden().frame(minHeight: 44)
                }
            }
            .disabled(model.configuring)
            .tint(BridgeBrand.link)
            .onChange(of: model.resolution) { _ in model.refreshFormats() }
            VStack(alignment: .leading, spacing: 8) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Zielbitrate")
                        bitrateValue
                    }
                } else {
                    HStack {
                        Text("Zielbitrate")
                        Spacer()
                        bitrateValue
                    }
                }
                Picker("Bitrate", selection: Binding(get: { model.bitrateMode }, set: { model.selectBitrate($0) })) {
                    Text("Niedrig").tag("low")
                    Text("Mittel").tag("medium")
                    Text("Hoch").tag("high")
                    Text("Eigene").tag("custom")
                }.pickerStyle(.menu).frame(minHeight: 44)
                .accessibilityHint("Niedrig 3, Mittel 10, Hoch 25 oder eigene Bitrate")
                if model.bitrateMode == "custom" {
                Slider(value: $model.bitrateMbps, in: 0.5...50, step: 0.5)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Zielbitrate in Mbit pro Sekunde")
                    .accessibilityValue("\(model.bitrateMbps, specifier: "%.1f")")
                Stepper("Bitrate ±0,5", value: $model.bitrateMbps, in: 0.5...50, step: 0.5).frame(minHeight: 44)
                }
            }.disabled(model.configuring)
            if model.running {
                Button("Videoeinstellungen übernehmen") { model.start(replaceCurrent: true) }
                    .buttonStyle(BridgeButtonStyle(primary: true)).disabled(model.configuring)
                hint("Verbindung startet kurz neu.")
            }
        }
    }
    private var bitrateValue: some View {
        Text("\(model.bitrateMbps, specifier: "%.1f") Mbit/s")
            .monospacedDigit().foregroundColor(BridgeBrand.foreground)
    }
    private var zoomCard: some View {
        BridgeCard("Zoom", symbol: "plus.magnifyingglass") {
            HStack {
                Text("\(model.zoom, specifier: "%.1f")×").font(.title3.weight(.medium)).monospacedDigit()
                Spacer()
                Button("1×") { model.setZoom(1) }
                    .buttonStyle(BridgeButtonStyle(primary: false))
            }
            Slider(value: Binding(
                get: { log2(max(model.minimumZoom, min(model.maximumZoom, model.zoom))) },
                set: { model.setZoom(pow(2, $0)) }
            ), in: log2(max(0.01, model.minimumZoom))...log2(max(model.minimumZoom + 0.001, model.maximumZoom)))
                .frame(minHeight: 44)
                .accessibilityLabel("Kamerazoom")
                .accessibilityValue("\(model.zoom, specifier: "%.1f")fach")
        }
        .disabled(!model.running || model.configuring || model.maximumZoom <= model.minimumZoom)
    }
    private var cameraCard: some View {
        BridgeCard("Kamera & Licht", symbol: "camera") {
            BridgeChoice("Kamera", selection: $model.frontCamera,
                         options: [("Rückkamera", false), ("Frontkamera", true)])
                .disabled(model.running)
                .onChange(of: model.frontCamera) { _ in model.refreshFormats() }
            Toggle("Licht", isOn: Binding(get: { model.torch }, set: { model.setTorch($0) }))
                .tint(BridgeBrand.primary)
                .disabled(!model.running || model.configuring || !model.torchAvailable)
        }
    }
    private var diagnosticsCard: some View {
        BridgeCard("Informationen", symbol: "info.circle") {
            hint("Keine Tonübertragung.")
            DisclosureGroup("Diagnose") {
                VStack(alignment: .leading, spacing: 7) {
                    Text(model.status)
                    Text(model.networkStatus)
                    Text("Kamera: \(model.capturedFrames) Bilder · Encoder: \(model.encodedFrames) Bilder · \(model.encodedBytes) Bytes").monospacedDigit()
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")")
                }.font(.caption).foregroundColor(BridgeBrand.secondary).padding(.top, 8)
            }.tint(BridgeBrand.link)
        }
    }
    private func actionBar(scrollTo: @escaping (String) -> Void) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    quickActions(scrollTo: scrollTo)
                    captureAction
                }
            } else {
                HStack(spacing: 8) {
                    quickActions(scrollTo: scrollTo)
                    captureAction
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(BridgeBrand.surface)
        .overlay(Rectangle().fill(BridgeBrand.line).frame(height: 1), alignment: .top)
    }
    private func quickActions(scrollTo: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Button("Video") { scrollTo("video") }
                .accessibilityHint("Zu Videoformat und Bitrate springen")
            Button("Zoom") { scrollTo("zoom") }
                .accessibilityHint("Zur Zoomsteuerung springen")
        }
        .buttonStyle(BridgeButtonStyle(primary: false, fillsWidth: true))
    }
    private var captureAction: some View {
        Button(model.running ? "Stoppen" : "Starten") {
            if model.running { model.stop() } else { model.start() }
        }
        .buttonStyle(BridgeButtonStyle(primary: true, fillsWidth: true))
        .disabled(!model.running && model.availableFPS.isEmpty)
        .accessibilityLabel(model.running ? "Kamera stoppen" : "Kamera starten")
    }
    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(BridgeBrand.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
// Observes the window's touch stream without competing with controls or scrolling.
private struct TouchActivityObserver: UIViewRepresentable {
    let onActivity: () -> Void
    func makeUIView(context: Context) -> TouchActivityView {
        let view = TouchActivityView(frame: .zero)
        view.recognizer.onActivity = onActivity
        return view
    }
    func updateUIView(_ uiView: TouchActivityView, context: Context) {
        uiView.recognizer.onActivity = onActivity
    }
    static func dismantleUIView(_ uiView: TouchActivityView, coordinator: ()) {
        uiView.detach()
        uiView.recognizer.onActivity = nil
    }
}
private final class TouchActivityView: UIView {
    let recognizer = PassiveTouchActivityRecognizer(target: nil, action: nil)
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.requiresExclusiveTouchType = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        window?.addGestureRecognizer(recognizer)
    }
    func detach() { recognizer.view?.removeGestureRecognizer(recognizer) }
}
private final class PassiveTouchActivityRecognizer: UIGestureRecognizer {
    var onActivity: (() -> Void)?
    private var activeTouches = Set<UITouch>()
    // Never recognize a gesture or establish a failure dependency. Staying possible
    // until touch-up lets long slider/scroll movements continue resetting the timer.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches.formUnion(touches)
        onActivity?()
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        onActivity?()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }
    private func finish(_ touches: Set<UITouch>) {
        activeTouches.subtract(touches)
        onActivity?()
        if activeTouches.isEmpty { state = .failed }
    }
    override func reset() {
        super.reset()
        activeTouches.removeAll()
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
private enum BridgeBrand {
    static let background = Color(red: 9/255, green: 13/255, blue: 20/255)
    static let surface = Color(red: 21/255, green: 29/255, blue: 43/255)
    static let subtle = Color(red: 21/255, green: 59/255, blue: 117/255)
    static let primary = Color(red: 45/255, green: 107/255, blue: 255/255)
    static let link = Color(red: 138/255, green: 176/255, blue: 255/255)
    static let foreground = Color(red: 237/255, green: 243/255, blue: 255/255)
    static let secondary = Color(red: 166/255, green: 180/255, blue: 203/255)
    static let line = Color(red: 41/255, green: 55/255, blue: 77/255)
}
private struct BridgeCard<Content: View>: View {
    let title: String
    let symbol: String
    let content: Content
    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                .foregroundColor(BridgeBrand.foreground)
            content
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(BridgeBrand.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(BridgeBrand.line))
    }
}
private struct BridgeChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(String, Value)]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, selection: Binding<Value>, options: [(String, Value)]) {
        self.title = title
        self._selection = selection
        self.options = options
    }
    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 4) { choices }
            } else {
                HStack(spacing: 4) { choices }
            }
        }
        .padding(4).background(BridgeBrand.background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .opacity(enabled ? 1 : 0.4)
    }
    private var choices: some View {
        ForEach(options.indices, id: \.self) { index in
            Button { selection = options[index].1 } label: {
                Text(options[index].0)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(selection == options[index].1 ? BridgeBrand.primary : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title): \(options[index].0)")
            .accessibilityValue(selection == options[index].1 ? "Ausgewählt" : "Nicht ausgewählt")
        }
    }
}
private struct BridgeButtonStyle: ButtonStyle {
    let primary: Bool
    var fillsWidth = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundColor(primary ? .white : BridgeBrand.foreground)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 44)
            .contentShape(Rectangle())
            .background(primary ? BridgeBrand.primary : BridgeBrand.subtle)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
    }
}
struct CameraPreview: UIViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer
    let enabled: Bool
    func makeUIView(context: Context) -> PreviewView {
        PreviewView(previewLayer: previewLayer)
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.attachPreview()
        uiView.isHidden = !enabled
        uiView.setNeedsLayout()
    }
}
final class PreviewView: UIView {
    private let cameraLayer: AVCaptureVideoPreviewLayer
    init(previewLayer: AVCaptureVideoPreviewLayer) {
        cameraLayer = previewLayer
        super.init(frame: .zero)
        attachPreview()
    }
    required init?(coder: NSCoder) { fatalError("Use init(previewLayer:)") }
    func attachPreview() {
        if cameraLayer.superlayer !== layer { layer.addSublayer(cameraLayer) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard cameraLayer.superlayer === layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cameraLayer.frame = bounds
        CATransaction.commit()
    }
}
