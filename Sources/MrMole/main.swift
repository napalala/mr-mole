import AppKit
import Foundation

struct TunnelProfile: Codable, Equatable {
    var id = UUID()
    var name: String
    var sshHost: String
    var sshUser: String
    var sshPort: Int
    var targetHost: String
    var targetPort: Int
    var localPort: Int
    var identityFile: String

    var isComplete: Bool {
        !name.trimmed.isEmpty &&
        !sshHost.trimmed.isEmpty &&
        !sshUser.trimmed.isEmpty &&
        sshPort > 0 &&
        !targetHost.trimmed.isEmpty &&
        targetPort > 0 &&
        localPort > 0 &&
        !identityFile.trimmed.isEmpty
    }
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CommandResult {
    let exitCode: Int32
    let output: String

    var succeeded: Bool { exitCode == 0 }
}

enum ConnectionHealth {
    case unknown
    case checking
    case ready
    case vpsFailed
    case targetFailed

    var marker: String {
        switch self {
        case .unknown: return "○"
        case .checking: return "◌"
        case .ready: return "●"
        case .vpsFailed, .targetFailed: return "●"
        }
    }

    var label: String {
        switch self {
        case .unknown: return "not checked"
        case .checking: return "checking"
        case .ready: return "ready"
        case .vpsFailed: return "VPS failed"
        case .targetFailed: return "target failed"
        }
    }
}

enum CommandRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 8) -> CommandResult {
        let task = Process()
        let outputPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = outputPipe
        task.standardError = outputPipe

        do {
            try task.run()
        } catch {
            return CommandResult(exitCode: 127, output: error.localizedDescription)
        }

        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            return CommandResult(exitCode: 124, output: "Timed out")
        }

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?.trimmed ?? ""
        return CommandResult(exitCode: task.terminationStatus, output: output)
    }
}

struct ProfileDiagnostic {
    let vps: CommandResult
    let target: CommandResult

    var health: ConnectionHealth {
        if !vps.succeeded { return .vpsFailed }
        if !target.succeeded { return .targetFailed }
        return .ready
    }
}

final class ProfileStore {
    static let shared = ProfileStore()

    private let fileURL: URL
    private(set) var profiles: [TunnelProfile] = []

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mr Mole", isDirectory: true)
        fileURL = appSupport.appendingPathComponent("profiles.json")
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([TunnelProfile].self, from: data) else {
            profiles = []
            return
        }
        profiles = decoded
    }

    func save(_ profiles: [TunnelProfile]) {
        self.profiles = profiles
        guard let data = try? JSONEncoder.pretty.encode(profiles) else { return }
        try? data.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

final class TunnelController {
    private var processes: [UUID: Process] = [:]
    private(set) var states: [UUID: String] = [:]
    private(set) var health: [UUID: ConnectionHealth] = [:]
    var onChange: (() -> Void)?

    func isRunning(_ id: UUID) -> Bool { processes[id]?.isRunning == true }
    func isActive(_ id: UUID) -> Bool {
        isRunning(id) || states[id] == "starting"
    }

    func start(_ profile: TunnelProfile) {
        guard profile.isComplete else {
            states[profile.id] = "incomplete"
            onChange?()
            NSSound.beep()
            return
        }
        guard !isRunning(profile.id) else { return }
        let task = Process()
        let errorPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        task.arguments = [
            "-N", "-T",
            "-p", String(profile.sshPort),
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-o", "IdentitiesOnly=yes",
            "-i", NSString(string: profile.identityFile).expandingTildeInPath,
            "-L", "127.0.0.1:\(profile.localPort):\(profile.targetHost):\(profile.targetPort)",
            "\(profile.sshUser)@\(profile.sshHost)"
        ]
        task.standardError = errorPipe
        task.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.processes[profile.id] = nil
                self?.states[profile.id] = "disconnected"
                self?.onChange?()
            }
        }
        do {
            states[profile.id] = "starting"
            try task.run()
            processes[profile.id] = task
            states[profile.id] = "running"
        } catch {
            states[profile.id] = "error: \(error.localizedDescription)"
        }
        onChange?()
        check(profile)
    }

    func stop(_ profile: TunnelProfile) {
        processes[profile.id]?.terminate()
        processes[profile.id] = nil
        states[profile.id] = "disconnected"
        health[profile.id] = .unknown
        onChange?()
    }

    func stopAll() {
        processes.values.forEach { $0.terminate() }
        processes.removeAll()
        states.removeAll()
        health.removeAll()
        onChange?()
    }

    func startAll(_ profiles: [TunnelProfile]) {
        profiles.filter(\.isComplete).forEach { start($0) }
    }

    func check(_ profile: TunnelProfile) {
        guard profile.isComplete else { return }
        health[profile.id] = .checking
        onChange?()
        DispatchQueue.global(qos: .userInitiated).async {
            let sshArguments = [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=5",
                "-o", "IdentitiesOnly=yes",
                "-i", NSString(string: profile.identityFile).expandingTildeInPath,
                "-p", String(profile.sshPort),
                "\(profile.sshUser)@\(profile.sshHost)"
            ]
            let vps = CommandRunner.run("/usr/bin/ssh", sshArguments + ["true"], timeout: 8)
            let target = CommandRunner.run("/usr/bin/ssh", sshArguments + [
                "nc -vz -w 3 \(profile.targetHost) \(profile.targetPort)"
            ], timeout: 10)
            let diagnostic = ProfileDiagnostic(vps: vps, target: target)
            DispatchQueue.main.async { [weak self] in
                self?.health[profile.id] = diagnostic.health
                self?.onChange?()
            }
        }
    }
}

final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private var profiles = ProfileStore.shared.profiles
    private let controller: TunnelController
    private let table = NSTableView()
    private let nameField = NSTextField()
    private let sshHostField = NSTextField()
    private let sshUserField = NSTextField()
    private let sshPortField = NSTextField()
    private let targetHostField = NSTextField()
    private let targetPortField = NSTextField()
    private let localPortField = NSTextField()
    private let identityField = NSTextField()
    private var selectedIndex: Int?
    var onSave: (() -> Void)?

    init(controller: TunnelController) {
        self.controller = controller
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 470),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Mr. Mole Settings"
        super.init(window: window)
        buildUI()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        window?.contentView?.addSubview(split)
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor),
            split.topAnchor.constraint(equalTo: window!.contentView!.topAnchor),
            split.bottomAnchor.constraint(equalTo: window!.contentView!.bottomAnchor)
        ])

        let left = NSView()
        let right = NSView()
        split.addSubview(left)
        split.addSubview(right)
        DispatchQueue.main.async { split.setPosition(250, ofDividerAt: 0) }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.title = "Connections"
        table.addTableColumn(column)
        table.headerView = nil
        table.delegate = self
        table.dataSource = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(scroll)

        let add = NSButton(title: "Add", target: self, action: #selector(addProfile))
        let remove = NSButton(title: "Remove", target: self, action: #selector(removeProfile))
        add.translatesAutoresizingMaskIntoConstraints = false
        remove.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(add)
        left.addSubview(remove)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: left.topAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: add.topAnchor, constant: -12),
            add.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 12),
            add.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -12),
            remove.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -12),
            remove.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -12)
        ])

        let intro = NSTextField(wrappingLabelWithString: "Create a secure local tunnel through an SSH server. After saving, start it from the Mole menu and connect your client to the local address shown below.")
        intro.font = .systemFont(ofSize: 14)
        intro.textColor = .secondaryLabelColor
        intro.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(intro)

        let fields: [(String, String, NSTextField)] = [
            ("Name", "A short label, for example Accounting", nameField),
            ("SSH host", "Public VPS hostname or IP address", sshHostField),
            ("SSH user", "User configured on the VPS", sshUserField),
            ("SSH port", "SSH service port, commonly 22", sshPortField),
            ("Target host", "Address visible from the VPS", targetHostField),
            ("Target port", "Service port on the target server", targetPortField),
            ("Local port", "Port you will enter in your client", localPortField),
            ("Identity file", "Private SSH key used for authentication", identityField)
        ]
        let form = NSGridView(views: fields.map {
            let hint = NSTextField(labelWithString: $0.1)
            hint.textColor = .secondaryLabelColor
            hint.font = .systemFont(ofSize: 11)
            return [NSTextField(labelWithString: $0.0), $0.2, hint]
        })
        form.rowSpacing = 10
        form.columnSpacing = 12
        form.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(form)
        let result = NSTextField(wrappingLabelWithString: "After starting: use localhost:<local port> in Windows App, Microsoft Remote Desktop, or another TCP client. Example: localhost:3391")
        result.textColor = .secondaryLabelColor
        result.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(result)
        let choose = NSButton(title: "Choose key...", target: self, action: #selector(chooseKey))
        let save = NSButton(title: "Save", target: self, action: #selector(saveProfile))
        choose.translatesAutoresizingMaskIntoConstraints = false
        save.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(choose)
        right.addSubview(save)
        NSLayoutConstraint.activate([
            intro.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 20),
            intro.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -20),
            intro.topAnchor.constraint(equalTo: right.topAnchor, constant: 22),
            form.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -20),
            form.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 22),
            result.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            result.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            result.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 18),
            choose.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            choose.topAnchor.constraint(equalTo: result.bottomAnchor, constant: 18),
            save.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            save.topAnchor.constraint(equalTo: result.bottomAnchor, constant: 18)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { profiles.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSView()
        let dot = NSView(frame: NSRect(x: 6, y: 7, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = profiles[row].isComplete
            ? NSColor.systemGreen.cgColor
            : NSColor.systemRed.cgColor
        cell.addSubview(dot)
        let label = NSTextField(labelWithString: profiles[row].name)
        label.frame = NSRect(x: 20, y: 2, width: 196, height: 20)
        cell.addSubview(label)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let index = table.selectedRow
        guard index >= 0 else { return }
        selectedIndex = index
        let p = profiles[index]
        nameField.stringValue = p.name
        sshHostField.stringValue = p.sshHost
        sshUserField.stringValue = p.sshUser
        sshPortField.stringValue = Self.portText(p.sshPort)
        targetHostField.stringValue = p.targetHost
        targetPortField.stringValue = Self.portText(p.targetPort)
        localPortField.stringValue = Self.portText(p.localPort)
        identityField.stringValue = p.identityFile
        identityField.toolTip = p.identityFile
    }

    @objc private func addProfile() {
        profiles.append(TunnelProfile(name: "New connection", sshHost: "", sshUser: "", sshPort: 0,
                                      targetHost: "", targetPort: 0, localPort: 0, identityFile: ""))
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: profiles.count - 1), byExtendingSelection: false)
    }

    @objc private func removeProfile() {
        guard let index = selectedIndex else { return }
        profiles.remove(at: index)
        selectedIndex = nil
        ProfileStore.shared.save(profiles)
        table.reloadData()
    }

    @objc private func chooseKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { identityField.stringValue = url.path }
    }

    @objc private func saveProfile() {
        guard let index = selectedIndex else { NSSound.beep(); return }
        let sshPort = Int(sshPortField.stringValue.trimmed) ?? 0
        let targetPort = Int(targetPortField.stringValue.trimmed) ?? 0
        let localPort = Int(localPortField.stringValue.trimmed) ?? 0
        let name = nameField.stringValue.trimmed.isEmpty ? "New connection" : nameField.stringValue.trimmed
        profiles[index] = TunnelProfile(id: profiles[index].id, name: name,
                                        sshHost: sshHostField.stringValue.trimmed, sshUser: sshUserField.stringValue.trimmed,
                                        sshPort: sshPort, targetHost: targetHostField.stringValue.trimmed,
                                        targetPort: targetPort, localPort: localPort,
                                        identityFile: identityField.stringValue.trimmed)
        ProfileStore.shared.save(profiles)
        table.reloadData()
        onSave?()
    }

    private static func portText(_ port: Int) -> String {
        port > 0 ? String(port) : ""
    }
}

final class HelpWindowController: NSWindowController {
    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 430),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "How to use Mr. Mole"
        super.init(window: window)

        let text = NSTextView(frame: .zero)
        text.isEditable = false
        text.isSelectable = true
        text.font = .systemFont(ofSize: 14)
        text.textContainerInset = NSSize(width: 22, height: 22)
        text.string = """
        Mr. Mole creates a local TCP tunnel through an SSH server. It is useful when a Windows server or another service is reachable from a VPS, but not directly from your Mac.

        Setup:
        1. Open Settings... and add a connection.
        2. Enter the VPS SSH details and choose your private SSH key.
        3. Enter the target host and port as seen from the VPS.
        4. Save the connection and choose Start from the Mole menu.

        Connect from a client:
        Use localhost:<local port> as the computer address. For example, if Local port is 3391, enter localhost:3391 in Windows App or Microsoft Remote Desktop.

        Other clients:
        The same local address works with any TCP client, including SSH, database tools, HTTPS tools, and other RDP clients.

        Mr. Mole is not a VPN. It forwards only the ports configured in your profiles.
        """
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor)
        ])
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = TunnelController()
    private var statusItem: NSStatusItem!
    private var menu = NSMenu()
    private var settingsWindow: SettingsWindowController?
    private var helpWindow: HelpWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "Mole"
        controller.onChange = { [weak self] in self?.rebuildMenu() }
        rebuildMenu()
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        appMenu.items.last?.target = self
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        NSApp.mainMenu = mainMenu
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        let profiles = ProfileStore.shared.profiles
        let activeProfiles = profiles.filter { controller.isActive($0.id) }
        let status: String
        if activeProfiles.isEmpty {
            status = "Status: All connections stopped"
        } else {
            status = "Status: " + activeProfiles.map { "\($0.name) connected" }.joined(separator: ", ")
        }
        let menuStatusItem = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        menuStatusItem.isEnabled = false
        menu.addItem(menuStatusItem)

        if profiles.isEmpty {
            let empty = NSMenuItem(title: "No connections configured", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            let startAllItem = NSMenuItem(title: "Start All", action: #selector(startAll), keyEquivalent: "a")
            startAllItem.target = self
            startAllItem.keyEquivalentModifierMask = [.command]
            menu.addItem(startAllItem)

            let stopAllItem = NSMenuItem(title: "Stop All", action: #selector(stopAll), keyEquivalent: "x")
            stopAllItem.target = self
            stopAllItem.keyEquivalentModifierMask = [.command]
            menu.addItem(stopAllItem)
            menu.addItem(.separator())
        }
        for profile in profiles {
            let active = controller.isActive(profile.id)
            let health = controller.health[profile.id] ?? .unknown
            let status = active ? " \(health.marker) \(health.label)" : ""
            let item = NSMenuItem(title: "\(active ? "Stop" : "Start") \(profile.name)\(status)",
                                  action: #selector(toggleProfile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.isEnabled = active || profile.isComplete
            menu.addItem(item)
        }
        if !profiles.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "How to use Mr. Mole", action: #selector(openHelp), keyEquivalent: "")
        menu.items.last?.target = self
        menu.addItem(withTitle: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        menu.items.last?.target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        menu.items.last?.target = self
        statusItem.menu = menu
        statusItem.button?.title = activeProfiles.isEmpty ? "Mole" : "Mole ●"
    }

    @objc private func toggleProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let profile = ProfileStore.shared.profiles.first(where: { $0.id == id }) else { return }
        if controller.isActive(profile.id) {
            controller.stop(profile)
        } else {
            controller.start(profile)
        }
    }

    @objc private func openSettings() {
        settingsWindow = SettingsWindowController(controller: controller)
        settingsWindow?.onSave = { [weak self] in self?.rebuildMenu() }
        settingsWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func startAll() {
        controller.startAll(ProfileStore.shared.profiles)
    }

    @objc private func stopAll() {
        controller.stopAll()
    }

    @objc private func openHelp() {
        helpWindow = HelpWindowController()
        helpWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quit() {
        controller.stopAll()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
