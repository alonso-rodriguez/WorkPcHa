import AppKit
import CoreAudio
import CoreLocation
import CoreMediaIO
import CoreWLAN
import Foundation

@main
struct MacCallHaAgentMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
        withExtendedLifetime(delegate) {}
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, CLLocationManagerDelegate {
    private var agent: HomeAssistantAgent?
    private var statusItem: NSStatusItem?
    private var configurationWindow: ConfigurationWindowController?
    private let locationManager = CLLocationManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        agent = HomeAssistantAgent()
        Task { await agent?.run() }
        locationManager.delegate = self
        requestLocationPermission()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "Call"
        item.button?.toolTip = "Mac Call HA Agent"
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings...", action: #selector(showConfiguration), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        item.menu = menu
        statusItem = item

        if !Configuration.fileExists {
            DispatchQueue.main.async { [weak self] in
                self?.showConfiguration()
            }
        }
    }

    @objc private func showConfiguration() {
        if configurationWindow == nil {
            configurationWindow = ConfigurationWindowController { [weak self] values in
                do {
                    try Configuration.save(values)
                    self?.requestLocationPermission()
                    Task { await self?.agent?.reloadConfiguration() }
                    self?.configurationWindow?.close()
                } catch {
                    self?.configurationWindow?.showError(error.localizedDescription)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        configurationWindow?.showWindow(nil)
        configurationWindow?.window?.makeKeyAndOrderFront(nil)
        configurationWindow?.focusURLField()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showConfiguration()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func requestLocationPermission() {
        guard CLLocationManager.locationServicesEnabled(),
              locationManager.authorizationStatus == .notDetermined else {
            return
        }
        locationManager.requestWhenInUseAuthorization()
    }

}

actor HomeAssistantAgent {
    private var configuration: Configuration?
    private var lastPayload: Data?
    private var lastSentAt = Date.distantPast

    init() {}

    func reloadConfiguration() {
        do {
            configuration = try Configuration.load()
            lastPayload = nil
            lastSentAt = .distantPast
            Task { @MainActor in
                AgentStatus.shared.update("Configuration loaded. Waiting for the allowed Wi-Fi network.")
            }
        } catch {
            configuration = nil
            NSLog("Mac Call HA Agent configuration error: %@", error.localizedDescription)
            Task { @MainActor in
                AgentStatus.shared.update("Configuration required: \(error.localizedDescription)")
            }
        }
    }

    func run() async {
        reloadConfiguration()

        while !Task.isCancelled {
            guard let configuration else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }

            guard let currentSSID = Network.currentSSID else {
                await AgentStatus.shared.update("Wi-Fi SSID unavailable. Allow Location access for this app in System Settings.")
                try? await Task.sleep(for: .seconds(configuration.pollIntervalSeconds))
                continue
            }

            guard currentSSID == configuration.allowedSSID else {
                await AgentStatus.shared.update("Paused: connected to \(currentSSID). Allowed Wi-Fi: \(configuration.allowedSSID).")
                try? await Task.sleep(for: .seconds(configuration.pollIntervalSeconds))
                continue
            }

            let deviceUsage = DeviceUsage.current
            let inCall = deviceUsage.microphoneInUse || deviceUsage.cameraInUse
            let deviceSummary = deviceUsage.activeDevices.isEmpty
                ? "none"
                : deviceUsage.activeDevices.joined(separator: ", ")
            let payload = Payload(
                state: inCall ? "on_call" : "idle",
                attributes: Attributes(
                    inCall: inCall,
                    microphoneInUse: deviceUsage.microphoneInUse,
                    cameraInUse: deviceUsage.cameraInUse,
                    apps: deviceUsage.activeDevices,
                    detectionMode: "device_in_use"))

            do {
                let encodedPayload = try JSONEncoder().encode(payload)
                let changed = encodedPayload != lastPayload
                let heartbeatDue = Date().timeIntervalSince(lastSentAt) >= configuration.heartbeatSeconds

                if changed || heartbeatDue {
                    let statusCode = try await sendWithRetry(encodedPayload, using: configuration)
                    lastPayload = encodedPayload
                    lastSentAt = Date()
                    await AgentStatus.shared.update("Sent \(payload.state) to Home Assistant. Devices in use: \(deviceSummary). Last response: HTTP \(statusCode). Wi-Fi: \(currentSSID).")
                } else {
                    await AgentStatus.shared.update("Monitoring \(payload.state). Devices in use: \(deviceSummary). Last response was successful. Wi-Fi: \(currentSSID).")
                }
            } catch {
                NSLog("Mac Call HA Agent request error: %@", error.localizedDescription)
                await AgentStatus.shared.update("Delivery failed: \(error.localizedDescription)")
            }

            try? await Task.sleep(for: .seconds(configuration.pollIntervalSeconds))
        }
    }

    private func sendWithRetry(_ body: Data, using configuration: Configuration) async throws -> Int {
        var lastError: Error?

        for attempt in 1 ... 10 {
            do {
                return try await send(body, using: configuration)
            } catch {
                lastError = error
                NSLog("Mac Call HA Agent attempt %d of 10 failed: %@", attempt, error.localizedDescription)
                await AgentStatus.shared.update("Sending to Home Assistant failed (attempt \(attempt) of 10): \(error.localizedDescription)")
                if attempt < 10 {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }

        throw lastError ?? AgentError.unexpectedResponse
    }

    private func send(_ body: Data, using configuration: Configuration) async throws -> Int {
        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(configuration.token)", forHTTPHeaderField: "Authorization")

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200 ... 299).contains(httpResponse.statusCode) else {
            throw AgentError.unexpectedResponse
        }
        return httpResponse.statusCode
    }
}

private struct DeviceUsage {
    let microphoneInUse: Bool
    let cameraInUse: Bool

    var activeDevices: [String] {
        var devices: [String] = []
        if microphoneInUse { devices.append("microphone") }
        if cameraInUse { devices.append("camera") }
        return devices
    }

    static var current: DeviceUsage {
        DeviceUsage(
            microphoneInUse: isDefaultInputRunning(),
            cameraInUse: isAnyCameraRunning())
    }

    private static func isDefaultInputRunning() -> Bool {
        var defaultInput = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)

        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &defaultInput) == noErr else {
            return false
        }

        return isAudioDeviceRunning(defaultInput)
    }

    private static func isAudioDeviceRunning(_ device: AudioDeviceID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)

        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    private static func isAnyCameraRunning() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0

        guard CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            &size) == noErr, size > 0 else {
            return false
        }

        var devices = [CMIODeviceID](repeating: 0, count: Int(size) / MemoryLayout<CMIODeviceID>.size)
        var usedSize: UInt32 = 0
        guard CMIOObjectGetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &usedSize,
            &devices) == noErr else {
            return false
        }

        return devices.contains { isCameraDeviceRunning($0) }
    }

    private static func isCameraDeviceRunning(_ device: CMIODeviceID) -> Bool {
        var running: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var usedSize: UInt32 = 0
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))

        return CMIOObjectGetPropertyData(device, &address, 0, nil, size, &usedSize, &running) == noErr && running != 0
    }
}

private enum Network {
    static var currentSSID: String? {
        CWWiFiClient.shared().interface()?.ssid()
    }
}

@MainActor
private final class AgentStatus {
    static let shared = AgentStatus()
    private(set) var message = "Starting..."

    func update(_ message: String) {
        self.message = message
    }
}

private struct Configuration {
    let endpoint: URL
    let token: String
    let allowedSSID: String
    let pollIntervalSeconds: Double
    let heartbeatSeconds: Double

    static let directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacCallHaAgent", isDirectory: true)
    static let file: URL = directory.appendingPathComponent("mac_call_ha.env")
    static var fileExists: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func load() throws -> Configuration {
        let values = try parseEnvironmentFile(at: file)

        guard let baseURL = values["HA_URL"],
              let entity = values["HA_ENTITY"],
              let token = values["HA_TOKEN"],
              let allowedSSID = values["ALLOWED_SSID"],
              let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/states/\(entity)"),
              !token.isEmpty, !allowedSSID.isEmpty else {
            throw AgentError.invalidConfiguration
        }

        return Configuration(
            endpoint: url,
            token: token,
            allowedSSID: allowedSSID,
            pollIntervalSeconds: Double(values["POLL_INTERVAL_SECONDS"] ?? "5") ?? 5,
            heartbeatSeconds: Double(values["HEARTBEAT_SECONDS"] ?? "300") ?? 300)
    }

    private static func parseEnvironmentFile(at file: URL) throws -> [String: String] {
        let contents = try String(contentsOf: file, encoding: .utf8)
        return contents.split(whereSeparator: \.isNewline).reduce(into: [:]) { values, rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else {
                return
            }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { values[String(key)] = String(value) }
        }
    }

    static func currentValues() -> [String: String] {
        (try? parseEnvironmentFile(at: file)) ?? [:]
    }

    static func save(_ values: [String: String]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let contents = ["HA_URL", "HA_ENTITY", "HA_TOKEN", "ALLOWED_SSID", "POLL_INTERVAL_SECONDS", "HEARTBEAT_SECONDS"]
            .map { "\($0)=\(values[$0] ?? "")" }
            .joined(separator: "\n") + "\n"
        try contents.write(to: file, atomically: true, encoding: .utf8)
    }
}

private final class ConfigurationWindowController: NSWindowController {
    private let urlField = NSTextField()
    private let entityField = NSTextField()
    private let tokenField = NSSecureTextField()
    private let ssidField = NSTextField()
    private let pollField = NSTextField()
    private let heartbeatField = NSTextField()
    private let errorLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "Starting...")
    private let save: ([String: String]) -> Void
    private var statusTimer: Timer?

    init(save: @escaping ([String: String]) -> Void) {
        self.save = save
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
        window.title = "Mac Call HA Agent Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildInterface()
        loadValues()
    }

    required init?(coder: NSCoder) { nil }

    func showError(_ message: String) {
        errorLabel.stringValue = message
    }

    func focusURLField() {
        window?.makeFirstResponder(urlField)
    }

    private func buildInterface() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        addRow(to: stack, label: "Home Assistant URL", field: urlField, pasteTag: 1)
        addRow(to: stack, label: "Entity", field: entityField)
        addRow(to: stack, label: "Token", field: tokenField, pasteTag: 2)
        addSSIDRow(to: stack)
        addRow(to: stack, label: "Poll interval (seconds)", field: pollField)
        addRow(to: stack, label: "Heartbeat (seconds)", field: heartbeatField)

        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 2
        stack.addArrangedSubview(errorLabel)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.preferredMaxLayoutWidth = 520
        stack.addArrangedSubview(statusLabel)

        let button = NSButton(title: "Save", target: self, action: #selector(saveConfiguration))
        button.bezelStyle = .rounded
        stack.addArrangedSubview(button)

        window?.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: window!.contentView!.topAnchor, constant: 24)
        ])

        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    private func addRow(to stack: NSStackView, label: String, field: NSTextField, pasteTag: Int? = nil) {
        let title = NSTextField(labelWithString: label)
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true

        var views: [NSView] = [title, field]
        if let pasteTag {
            let button = NSButton(title: "Paste", target: self, action: #selector(pasteFromClipboard(_:)))
            button.tag = pasteTag
            views.append(button)
        }

        let row = NSStackView(views: views)
        row.spacing = 12
        title.widthAnchor.constraint(equalToConstant: 155).isActive = true
        field.widthAnchor.constraint(equalToConstant: pasteTag == nil ? 325 : 240).isActive = true
        stack.addArrangedSubview(row)
    }

    private func addSSIDRow(to stack: NSStackView) {
        let title = NSTextField(labelWithString: "Allowed Wi-Fi SSID")
        let button = NSButton(title: "Use Current Wi-Fi", target: self, action: #selector(useCurrentSSID))
        let fields = NSStackView(views: [ssidField, button])
        fields.spacing = 8
        ssidField.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let row = NSStackView(views: [title, fields])
        row.spacing = 12
        title.widthAnchor.constraint(equalToConstant: 155).isActive = true
        stack.addArrangedSubview(row)
    }

    private func loadValues() {
        let values = Configuration.currentValues()
        urlField.stringValue = values["HA_URL"] ?? ""
        entityField.stringValue = values["HA_ENTITY"] ?? "sensor.mac_call_status"
        tokenField.stringValue = values["HA_TOKEN"] ?? ""
        ssidField.stringValue = values["ALLOWED_SSID"] ?? ""
        pollField.stringValue = values["POLL_INTERVAL_SECONDS"] ?? "5"
        heartbeatField.stringValue = values["HEARTBEAT_SECONDS"] ?? "300"
        refreshStatus()
    }

    @objc private func saveConfiguration() {
        let values = [
            "HA_URL": urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            "HA_ENTITY": entityField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            "HA_TOKEN": tokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            "ALLOWED_SSID": ssidField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            "POLL_INTERVAL_SECONDS": pollField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            "HEARTBEAT_SECONDS": heartbeatField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        ]

        guard !values["HA_URL"]!.isEmpty, !values["HA_ENTITY"]!.isEmpty,
              !values["HA_TOKEN"]!.isEmpty, !values["ALLOWED_SSID"]!.isEmpty else {
            showError("URL, entity, token, and Wi-Fi SSID are required.")
            return
        }
        errorLabel.stringValue = ""
        save(values)
    }

    @objc private func useCurrentSSID() {
        guard let ssid = Network.currentSSID, !ssid.isEmpty else {
            showError("Current Wi-Fi could not be read. Allow Location access for Mac Call HA Agent in System Settings.")
            return
        }
        ssidField.stringValue = ssid
        errorLabel.stringValue = ""
    }

    @objc private func pasteFromClipboard(_ sender: NSButton) {
        guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty else {
            showError("The clipboard does not contain text to paste.")
            return
        }

        switch sender.tag {
        case 1:
            urlField.stringValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        case 2:
            tokenField.stringValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            return
        }
        errorLabel.stringValue = ""
    }

    private func refreshStatus() {
        statusLabel.stringValue = "Status: \(AgentStatus.shared.message)"
    }

    deinit {
        statusTimer?.invalidate()
    }
}

private struct Payload: Encodable {
    let state: String
    let attributes: Attributes
}

private struct Attributes: Encodable {
    let inCall: Bool
    let microphoneInUse: Bool
    let cameraInUse: Bool
    let apps: [String]
    let detectionMode: String

    enum CodingKeys: String, CodingKey {
        case inCall = "in_call"
        case microphoneInUse = "microphone_in_use"
        case cameraInUse = "camera_in_use"
        case apps
        case detectionMode = "detection_mode"
    }
}

private enum AgentError: LocalizedError {
    case invalidConfiguration
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "Missing or invalid mac_call_ha.env configuration."
        case .unexpectedResponse: return "Home Assistant returned an unsuccessful response."
        }
    }
}
