import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

enum Language: CaseIterable {
    case english, albanian

    // The shortcuts. Change these to use others.
    var shortcut: (key: Int, modifiers: Int, name: String) {
        switch self {
        case .english: (kVK_Space, cmdKey | shiftKey, "⌘⇧Space")
        case .albanian: (kVK_Space, controlKey | shiftKey, "⌃⇧Space")
        }
    }
    var name: String { self == .english ? "English" : "Albanian" }
    var badge: String { self == .english ? "🎙" : "🎙 SQ" }
}

/// One dictation.
final class Session {
    let language: Language
    let sink: SampleSink
    var ended = false // the recording is complete
    private let target = NSWorkspace.shared.frontmostApplication
    var app: String? { target?.localizedName }
    /// The user went to another app. Nothing more is typed, even after going back.
    private(set) var leftApp = false
    func checkApp() {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target?.processIdentifier { leftApp = true }
    }
    var isPrivate = false // a password field was active, so keep it out of the history
    init(_ language: Language, _ sink: SampleSink) {
        self.language = language
        self.sink = sink
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Holding the shortcut longer than this makes it push-to-talk.
    static let holdSeconds = 0.5
    static let maxRecordingSeconds = 600.0
    /// The Albanian model leaves memory after this long without use.
    static let unloadSeconds = 600.0

    enum State { case idle, recording, finishing }

    private var state = State.idle { didSet { updateIcon() } }
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let hud = HUD()
    private let recorder = Recorder()
    private var engines: [Language: Task<DictationEngine, Error>] = [:]
    private var unload: Timer?
    private var work: [Language: Task<Void, Never>] = [:]
    private var hotKeys: [HotKey] = []
    private var escapeKey: HotKey?
    private var startedAt: Date?
    private var timeout: Timer?
    private var lastText = ""
    private var savesHistory: Bool {
        get { UserDefaults.standard.object(forKey: "saveHistory") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "saveHistory") }
    }
    private var session: Session?
    private let typer = Typer()

    func applicationDidFinishLaunching(_ notification: Notification) {
        updateIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        for language in Language.allCases {
            let shortcut = language.shortcut
            if let hotKey = HotKey(key: shortcut.key, modifiers: shortcut.modifiers,
                                   onPress: { [weak self] in self?.pressed(language) },
                                   onRelease: { [weak self] in self?.released(language) }) {
                hotKeys.append(hotKey)
            } else { hud.show("\(shortcut.name) is used by another app", for: 5) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.session else { return }
                session.checkApp()
                if session.leftApp { self.finish() }
            }
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        Task {
            do {
                _ = try await engine(for: .english).value
                if state == .idle { hud.dismiss() }
            } catch {
                engines[.english] = nil // try again at the next dictation
                hud.show("Could not load the speech model: \(error.localizedDescription)", for: 8)
            }
        }
    }

    /// The model for a language, loaded on first use. English loads at launch.
    private func engine(for language: Language) -> Task<DictationEngine, Error> {
        if let engine = engines[language] { return engine }
        let progress: @Sendable (Double) -> Void = { [weak self] fraction in
            guard fraction < 1 else { return }
            Task { @MainActor [weak self] in self?.showDownload(fraction) }
        }
        let engine = Task.detached { () -> DictationEngine in
            switch language {
            case .english: try await SpeechEngine(progress: progress)
            case .albanian: try await AlbanianEngine(progress: progress)
            }
        }
        engines[language] = engine
        return engine
    }

    private func showDownload(_ fraction: Double) {
        if state != .finishing { hud.show("Downloading speech model… \(Int(fraction * 100))%", for: 5) }
    }

    // MARK: Shortcut

    private func pressed(_ language: Language) {
        switch state {
        case .idle: start(language)
        case .recording: finish()
        case .finishing: break
        }
    }

    private func released(_ language: Language) {
        // The second tap already moved us out of .recording, so this is always the starting press.
        guard state == .recording, session?.language == language, let startedAt, Date().timeIntervalSince(startedAt) > Self.holdSeconds else { return }
        finish()
    }

    // MARK: Recording

    private func start(_ language: Language) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return
        default:
            hud.show("Allow Murmur under Privacy & Security → Microphone", for: 5)
            return
        }
        let session: Session
        do { session = Session(language, try recorder.start(onInterrupted: { [weak self] in self?.finish() })) } catch {
            hud.show(error.localizedDescription, for: 4)
            return
        }
        self.session = session
        typer.begin()
        lastText = ""
        startedAt = Date()
        state = .recording
        unload?.invalidate()
        showListening(language)
        escapeKey = HotKey(key: kVK_Escape, modifiers: 0, onPress: { [weak self] in self?.cancel() })
        timeout = .scheduledTimer(withTimeInterval: Self.maxRecordingSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        let previous = work[language]
        work[language] = Task { await listen(to: session, after: previous) }
    }

    private func showListening(_ language: Language) {
        // The words appear at the cursor, so only show that the microphone is on.
        if Typer.allowed { hud.show(language.badge, compact: true) }
        else { hud.show("\(language.badge) Listening…  \(language.shortcut.name) to finish, Esc to stop") }
    }

    /// Feeds the recording to the model as it grows and types what comes back.
    private func listen(to session: Session, after previous: Task<Void, Never>?) async {
        do {
            // Loading takes seconds, or minutes the first time. The recording goes on meanwhile.
            let notice = Task {
                try await Task.sleep(for: .milliseconds(500))
                if self.session === session {
                    hud.show("\(session.language.badge) Preparing \(session.language.name)… keep talking, the text will follow")
                }
            }
            let engine: DictationEngine
            do { engine = try await self.engine(for: session.language).value } catch {
                notice.cancel()
                engines[session.language] = nil // try again next time
                throw error
            }
            notice.cancel()
            if self.session === session, state == .recording { showListening(session.language) }
            await previous?.value // an engine handles one dictation at a time
            guard self.session === session else { return }
            try await engine.reset()
            var fed = 0
            while self.session === session { // until cancelled
                let ended = session.ended
                let audio = session.sink.samples(from: fed)
                fed += audio.count
                var text = try await engine.feed(audio)
                if ended { text = try await engine.finish() }
                guard self.session === session else { return }
                show(text)
                if ended { return deliver() }
                try await Task.sleep(for: .milliseconds(40))
            }
        } catch {
            guard self.session === session else { return }
            if state == .recording { endCapture(); recorder.stop() }
            deliver(error)
        }
    }

    private func show(_ text: String) {
        if IsSecureEventInputEnabled() { session?.isPrivate = true }
        lastText = text
        session?.checkApp()
        if Typer.allowed, session?.leftApp == false { typer.show(text) }
        if !Typer.allowed, state == .recording, !text.isEmpty { hud.show("\(session?.language.badge ?? "🎙") " + (text.count > 60 ? "…" + text.suffix(60) : text)) }
    }

    private func endCapture() {
        escapeKey?.unregister()
        escapeKey = nil
        timeout?.invalidate()
        startedAt = nil
        unload = .scheduledTimer(withTimeInterval: Self.unloadSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.engines[.albanian] = nil }
        }
    }

    private func cancel() {
        guard state == .recording else { return }
        endCapture()
        recorder.stop()
        let failure = saveToHistory()
        session = nil
        state = .idle
        hud.show(failure ?? "Stopped", for: failure == nil ? 0.8 : 5)
    }

    private func finish() {
        guard state == .recording, let session else { return }
        endCapture()
        state = .finishing
        // Let the last audio buffer arrive so the final word is not clipped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in
            recorder.stop()
            session.ended = true
        }
    }

    /// Returns a message if saving failed.
    private func saveToHistory() -> String? {
        guard savesHistory, !lastText.isEmpty, let session, !session.isPrivate, !IsSecureEventInputEnabled() else { return nil }
        do { try History.standard.add(lastText, app: session.app) } catch {
            return "Could not save to history: \(error.localizedDescription)"
        }
        return nil
    }

    private func deliver(_ error: Error? = nil) {
        let failure = saveToHistory()
        let leftApp = session?.leftApp == true
        session = nil
        state = .idle
        if let error {
            hud.show(error.localizedDescription, for: 5)
        } else if lastText.isEmpty {
            hud.show("Heard nothing", for: 1.2)
        } else if let failure {
            hud.show(failure, for: 5)
        } else if Typer.allowed, leftApp {
            hud.show("Stopped because you switched apps. The full text is under Copy Last Transcript", for: 5)
        } else if Typer.allowed {
            hud.dismiss()
        } else {
            copyLast()
            hud.show("Copied. Press ⌘V (allow Murmur under Accessibility to type for you)", for: 5)
        }
    }

    // MARK: Menu bar

    private func updateIcon() {
        let name = switch state {
        case .idle: "waveform"
        case .recording: "mic.fill"
        case .finishing: "ellipsis"
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Murmur")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.contentTintColor = state == .recording ? .systemRed : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
        }
        for language in Language.allCases { add("\(language.name): tap or hold \(language.shortcut.name)", nil) }
        menu.addItem(.separator())
        if !lastText.isEmpty { add("Copy Last Transcript", #selector(copyLast)) }
        let recent = History.standard.recent(10)
        if !recent.isEmpty {
            let submenu = NSMenu()
            for entry in recent {
                let title = entry.text.count > 60 ? entry.text.prefix(60) + "…" : entry.text
                let item = submenu.addItem(withTitle: title, action: #selector(copyEntry(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.text
                item.toolTip = "\(entry.heading)\n\(entry.text)\n\nClick to copy"
            }
            menu.addItem(withTitle: "Recent Dictations", action: nil, keyEquivalent: "").submenu = submenu
        }
        add("Open History Folder", #selector(openHistory))
        add("Save History", #selector(toggleHistory), on: savesHistory)
        if !recent.isEmpty { add("Clear History…", #selector(clearHistory)) }
        menu.addItem(.separator())
        if !AXIsProcessTrusted() { add("Allow Typing (Accessibility)…", #selector(openAccessibility)) }
        add("Open at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add("Quit Murmur", #selector(quit))
    }

    @objc private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastText, forType: .string)
    }

    @objc private func copyEntry(_ item: NSMenuItem) {
        guard let text = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        hud.show("Copied", for: 0.8)
    }

    @objc private func openHistory() {
        do {
            try History.standard.createFolder()
            NSWorkspace.shared.open(History.standard.folder)
        } catch { hud.show(error.localizedDescription, for: 5) }
    }

    @objc private func toggleHistory() { savesHistory.toggle() }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Delete all saved dictations?"
        alert.informativeText = "This cannot be undone."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try History.standard.clear()
            lastText = ""
        } catch { hud.show(error.localizedDescription, for: 5) }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { hud.show(error.localizedDescription, for: 4) }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

// `Murmur --stream file.wav` replays a file at real-time pace and prints each piece as it would be typed.
func replay(_ path: String) async throws {
    let samples = try loadSamples(URL(fileURLWithPath: path))
    let environment = ProcessInfo.processInfo.environment
    let tier = environment["MURMUR_TIER"].flatMap(SpeechEngine.Tier.init) ?? .fastest
    let loading = Date()
    let engine: DictationEngine = environment["MURMUR_LANGUAGE"] == "sq"
        ? try await AlbanianEngine() : try await SpeechEngine(tier: tier)
    print(String(format: "loaded in %.1f s", Date().timeIntervalSince(loading)))
    let speed = environment["MURMUR_SPEED"].flatMap(Double.init) ?? 1
    let rate = Double(SpeechEngine.sampleRate), total = Double(samples.count) / rate
    let started = Date()
    var fed = 0, busy = 0.0, slowest = 0.0, typed = "", rewrites = 0
    while true {
        let now = Date().timeIntervalSince(started)
        let end = min(samples.count, Int(now * rate * speed)), ended = end == samples.count
        let begin = Date()
        var text = try await engine.feed(Array(samples[fed..<end]))
        fed = end
        if ended { text = try await engine.finish() }
        let took = Date().timeIntervalSince(begin)
        busy += took
        slowest = max(slowest, took)
        if !text.hasPrefix(typed) { rewrites += 1 }
        if text != typed { print(String(format: "%6.2f ", Date().timeIntervalSince(started)) + text.dropFirst(typed.count)) }
        typed = text
        if ended { break }
        try await Task.sleep(for: .milliseconds(40))
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("TEXT: \(typed)")
    print(String(format: "%.1f s of audio, busy %.0f%% of the time, slowest step %.2f s, %d rewrites, %.0f MB peak memory",
                 total, busy / total * 100, slowest, rewrites, Double(usage.ru_maxrss) / 1e6))
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--stream" {
    Task.detached {
        do { try await replay(CommandLine.arguments[2]); exit(0) } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    dispatchMain()
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
