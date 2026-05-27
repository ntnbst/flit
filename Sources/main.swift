import Cocoa
import ApplicationServices
import Darwin

// MARK: - Keycodes
private let kTab:       Int64 = 48
private let kEscape:    Int64 = 53
private let kSpace:     Int64 = 49
private let kReturn:    Int64 = 36
private let kBackspace: Int64 = 51
private let kSlash:     Int64 = 44
private let kH:         Int64 = 4
private let kL:         Int64 = 37
private let kJ:         Int64 = 38
private let kK:         Int64 = 40

// ⌘1–⌘9 → 0-based slot index
private let kNumberSlots: [Int64: Int] = [
    18:0, 19:1, 20:2, 21:3, 23:4, 22:5, 26:6, 28:7, 25:8
]

// Keycode → character (for search input + first-letter jump)
private let keycodeToChar: [Int64: Character] = [
    0:"a",  1:"s",  2:"d",  3:"f",  4:"h",  5:"g",  6:"z",  7:"x",
    8:"c",  9:"v",  11:"b", 12:"q", 13:"w", 14:"e", 15:"r", 16:"y",
    17:"t", 18:"1", 19:"2", 20:"3", 21:"4", 22:"6", 23:"5", 25:"9",
    26:"7", 28:"8", 29:"0", 31:"o", 32:"u", 34:"i", 35:"p", 37:"l",
    38:"j", 40:"k", 45:"n", 46:"m"
]

// MARK: - Config

struct AppSwitcherConfig: Codable {
    var accentColor:       String = "#7aa2f7"
    var backgroundColor:   String = "#1a1b26"
    var backgroundOpacity: Double = 0.85
    var fontSize:          Int    = 13
    var showIcons:         Bool   = true
    var showWindowDots:    Bool   = true
    var showNumberHints:   Bool   = true
    var showMemory:        Bool   = true
    var blurBackground:   Bool   = true
}

final class ConfigManager {
    static let shared = ConfigManager()
    private(set) var current = AppSwitcherConfig()
    private var watchSource: DispatchSourceFileSystemObject?
    private var watchFD: Int32 = -1

    private var configURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/flit")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("flit.json")
    }

    func load() {
        let url = configURL
        if !FileManager.default.fileExists(atPath: url.path) { writeDefaults(to: url) }
        reload(from: url)
        startWatching(url)
    }

    private func reload(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppSwitcherConfig.self, from: data)
        else { return }
        current = decoded
    }

    private func writeDefaults(to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(AppSwitcherConfig()) {
            try? data.write(to: url)
        }
    }

    private func startWatching(_ url: URL) {
        // Watch the directory, not the file — editors do atomic saves (write+rename)
        // which orphans a file-level fd. Directory .write fires on any rename inside it.
        let dir = url.deletingLastPathComponent()
        watchFD = open(dir.path, O_EVTONLY)
        guard watchFD >= 0 else { return }
        watchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: watchFD, eventMask: .write, queue: .main
        )
        watchSource?.setEventHandler { [weak self] in
            guard let self else { return }
            self.reload(from: self.configURL)
            if switcher.isVisible { switcher.redrawCurrent() }
        }
        watchSource?.resume()
    }
}

// MARK: - NSColor hex helper

extension NSColor {
    convenience init?(hex: String) {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard s.count == 6, let val = UInt64(s, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((val >> 16) & 0xff) / 255,
            green:   CGFloat((val >>  8) & 0xff) / 255,
            blue:    CGFloat( val        & 0xff) / 255,
            alpha:   1
        )
    }
}

// MARK: - Window count helper (one fast system call for all apps)

private func fetchWindowCounts() -> [pid_t: Int] {
    var counts: [pid_t: Int] = [:]
    guard let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
    ) as? [[String: Any]] else { return counts }
    for info in list {
        guard let pid   = info[kCGWindowOwnerPID as String] as? pid_t,
              let layer = info[kCGWindowLayer    as String] as? Int,
              layer == 0
        else { continue }
        let name = info[kCGWindowName as String] as? String ?? ""
        guard !name.isEmpty else { continue }
        counts[pid, default: 0] += 1
    }
    return counts
}

// MARK: - Globals

var gEventTap:    CFMachPort?
var gPreviousApp: NSRunningApplication?
var gCurrentApp:  NSRunningApplication?
let configManager = ConfigManager.shared
let switcher      = SwitcherController()

// MARK: - SwitcherController

final class SwitcherController {

    // MARK: State — app mode
    private var panel:         NSPanel?
    private var apps:          [NSRunningApplication] = []
    private var selectedIndex  = 0
    private(set) var isVisible = false
    private var windowCounts:  [pid_t: Int] = [:]
    private var memoryMap:     [pid_t: UInt64] = [:]

    // MARK: State — window mode
    private(set) var windowMode        = false
    private var axWindows:             [(title: String, element: AXUIElement)] = []
    private var selectedWindowIndex    = 0

    // MARK: State — search mode
    private(set) var searchMode        = false
    private var searchQuery            = ""
    private var allSearchResults:      [SearchResult] = []
    private var filteredResults:       [SearchResult] = []
    private var selectedResultIndex    = 0

    struct SearchResult {
        let title: String; let appName: String
        let icon: NSImage?; let element: AXUIElement
        let app: NSRunningApplication
    }

    // MARK: Colors & font (always read live from config)

    private var cfg:        AppSwitcherConfig { configManager.current }
    private var accent:     NSColor { NSColor(hex: cfg.accentColor)     ?? .systemBlue }
    private var bgColor:    NSColor { NSColor(hex: cfg.backgroundColor) ?? NSColor(srgbRed:0.10,green:0.11,blue:0.15,alpha:1) }
    private var textNormal: NSColor { NSColor(hex: "#a9b1d6") ?? .white }
    private var textDim:    NSColor { NSColor(hex: "#565f89") ?? .gray  }
    private var dotGreen:   NSColor { NSColor(hex: "#9ece6a") ?? .green }
    private var border:     NSColor { NSColor(hex: "#414868") ?? .darkGray }
    private var mono: NSFont {
        NSFont(name: "SF Mono", size: CGFloat(cfg.fontSize))
            ?? .monospacedSystemFont(ofSize: CGFloat(cfg.fontSize), weight: .regular)
    }

    // MARK: Dimensions
    private static let panelW:          CGFloat = 460
    private static let searchW:         CGFloat = 420
    private static let windowW:         CGFloat = 420
    private static let rowH:            CGFloat = 44
    private static let winRowH:         CGFloat = 40
    private static let srchRowH:        CGFloat = 40
    private static let srchQueryH:      CGFloat = 40
    private static let maxApps: Int = 8
    private static let maxWins: Int = 8
    private static let maxSrch: Int = 8

    // MARK: Memory helpers

    private func rssBytes(for pid: pid_t) -> UInt64 {
        var info = proc_taskinfo()
        let ret  = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info,
                                Int32(MemoryLayout<proc_taskinfo>.size))
        return ret > 0 ? info.pti_resident_size : 0
    }

    private func formatRSS(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb >= 1024 { return String(format: "%.1fG", mb / 1024) }
        return "\(Int(mb.rounded()))M"
    }

    // MARK: App list

    private func sortedApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .sorted { ($0.localizedName ?? "").lowercased() < ($1.localizedName ?? "").lowercased() }
    }

    // MARK: App mode actions

    func showOrAdvance(forward: Bool) {
        if !isVisible {
            apps         = sortedApps()
            guard !apps.isEmpty else { return }
            windowCounts = fetchWindowCounts()
            memoryMap    = Dictionary(uniqueKeysWithValues:
                apps.map { ($0.processIdentifier, rssBytes(for: $0.processIdentifier)) }
            )
            let curPID    = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let curIdx    = apps.firstIndex { $0.processIdentifier == curPID } ?? 0
            selectedIndex = curIdx
            isVisible     = true
            buildAppPanel()
        } else {
            selectedIndex = forward ? (selectedIndex + 1) % apps.count
                                    : (selectedIndex - 1 + apps.count) % apps.count
        }
        redraw()
    }

    func confirmCurrent() {
        if searchMode  { confirmSearch(); return }
        if windowMode  { confirmWindow(); return }
        confirmApp()
    }

    private func confirmApp() {
        defer { dismiss() }
        guard isVisible, selectedIndex < apps.count else { return }
        apps[selectedIndex].activate(options: [])
    }

    func dismiss() {
        panel?.orderOut(nil); panel = nil
        isVisible = false; windowMode = false; searchMode = false
        searchQuery = ""; allSearchResults = []; filteredResults = []
        axWindows = []; selectedWindowIndex = 0; selectedResultIndex = 0
        memoryMap = [:]
    }

    func hideSelected() {
        guard isVisible, !windowMode, !searchMode, selectedIndex < apps.count else { return }
        apps[selectedIndex].hide()
        apps         = sortedApps()
        windowCounts = fetchWindowCounts()
        selectedIndex = min(selectedIndex, max(0, apps.count - 1))
        redraw()
    }

    func jumpToSlot(_ slot: Int) {
        guard isVisible, !windowMode, !searchMode else { return }
        let visible  = min(apps.count, Self.maxApps)
        var startIdx = max(0, selectedIndex - visible / 2)
        startIdx     = min(startIdx, max(0, apps.count - visible))
        let target   = startIdx + slot
        guard target < apps.count else { return }
        selectedIndex = target
        redraw()
    }

    func firstLetterJump(char: Character) {
        guard isVisible, !windowMode, !searchMode, !apps.isEmpty else { return }
        let lower = Character(char.lowercased())
        let start = (selectedIndex + 1) % apps.count
        for offset in 0..<apps.count {
            let idx = (start + offset) % apps.count
            if (apps[idx].localizedName ?? "").lowercased().first == lower {
                selectedIndex = idx
                redraw()
                return
            }
        }
    }

    // MARK: Window mode

    func enterWindowMode() {
        guard isVisible, !windowMode, !searchMode, selectedIndex < apps.count else { return }
        let app   = apps[selectedIndex]
        let count = windowCounts[app.processIdentifier] ?? 0

        if count == 0 { openNewWindow(for: app); return }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var raw: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, "AXWindows" as CFString, &raw) == .success,
              let rawWins = raw as? [AXUIElement] else { return }
        axWindows = rawWins.compactMap { win in
            var tv: AnyObject?
            guard AXUIElementCopyAttributeValue(win, "AXTitle" as CFString, &tv) == .success,
                  let t = tv as? String, !t.isEmpty else { return nil }
            return (title: t, element: win)
        }
        guard !axWindows.isEmpty else { return }
        windowMode = true; selectedWindowIndex = 0
        panel?.orderOut(nil); panel = nil
        buildWindowPanel()
    }

    private func openNewWindow(for app: NSRunningApplication) {
        app.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let src  = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: src, virtualKey: 45, keyDown: true)
            let up   = CGEvent(keyboardEventSource: src, virtualKey: 45, keyDown: false)
            down?.flags = .maskCommand; up?.flags = .maskCommand
            down?.post(tap: .cgAnnotatedSessionEventTap)
            up?.post(tap: .cgAnnotatedSessionEventTap)
        }
        dismiss()
    }

    func exitWindowMode() {
        windowMode = false; axWindows = []; selectedWindowIndex = 0
        panel?.orderOut(nil); panel = nil
        buildAppPanel(); redraw()
    }

    func advanceWindow(forward: Bool) {
        guard windowMode, !axWindows.isEmpty else { return }
        selectedWindowIndex = forward ? (selectedWindowIndex + 1) % axWindows.count
                                      : (selectedWindowIndex - 1 + axWindows.count) % axWindows.count
        redrawWindows()
    }

    private func confirmWindow() {
        guard windowMode, selectedWindowIndex < axWindows.count else { confirmApp(); return }
        let win = axWindows[selectedWindowIndex]
        AXUIElementPerformAction(win.element, "AXRaise" as CFString)
        apps[selectedIndex].activate(options: [])
        dismiss()
    }

    // MARK: Search mode

    func enterSearchMode() {
        guard isVisible, !windowMode, !searchMode else { return }
        allSearchResults = []
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var raw: AnyObject?
            guard AXUIElementCopyAttributeValue(axApp, "AXWindows" as CFString, &raw) == .success,
                  let rawWins = raw as? [AXUIElement] else { continue }
            for win in rawWins {
                var tv: AnyObject?
                guard AXUIElementCopyAttributeValue(win, "AXTitle" as CFString, &tv) == .success,
                      let t = tv as? String, !t.isEmpty else { continue }
                allSearchResults.append(SearchResult(
                    title: t, appName: app.localizedName ?? "",
                    icon: app.icon, element: win, app: app
                ))
            }
        }
        searchMode = true; searchQuery = ""
        filteredResults = allSearchResults; selectedResultIndex = 0
        panel?.orderOut(nil); panel = nil
        buildSearchPanel()
    }

    func exitSearchMode() {
        searchMode = false; searchQuery = ""
        allSearchResults = []; filteredResults = []; selectedResultIndex = 0
        panel?.orderOut(nil); panel = nil
        buildAppPanel(); redraw()
    }

    func appendSearchChar(_ ch: Character) {
        guard searchMode else { return }
        searchQuery.append(ch)
        applyFilter()
    }

    func deleteSearchChar() {
        guard searchMode, !searchQuery.isEmpty else { return }
        searchQuery.removeLast()
        applyFilter()
    }

    private func applyFilter() {
        let q = searchQuery.lowercased()
        filteredResults = q.isEmpty ? allSearchResults : allSearchResults.filter {
            $0.title.lowercased().contains(q) || $0.appName.lowercased().contains(q)
        }
        selectedResultIndex = 0
        redrawSearch()
    }

    func advanceSearch(forward: Bool) {
        guard searchMode, !filteredResults.isEmpty else { return }
        selectedResultIndex = forward ? (selectedResultIndex + 1) % filteredResults.count
                                      : (selectedResultIndex - 1 + filteredResults.count) % filteredResults.count
        redrawSearch()
    }

    private func confirmSearch() {
        guard searchMode, selectedResultIndex < filteredResults.count else { dismiss(); return }
        let r = filteredResults[selectedResultIndex]
        AXUIElementPerformAction(r.element, "AXRaise" as CFString)
        r.app.activate(options: [])
        dismiss()
    }

    // MARK: Redraw dispatch

    func redrawCurrent() {
        if searchMode { redrawSearch();   return }
        if windowMode { redrawWindows();  return }
        redraw()
    }

    // MARK: - Panel factory

    private func centeredOrigin(size: CGSize) -> NSPoint {
        let s = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1440,height:900)
        return NSPoint(x: s.midX - size.width/2, y: s.midY - size.height/2)
    }

    private func makePanel(size: CGSize) -> NSPanel {
        let origin = centeredOrigin(size: size)
        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask:   [.borderless, .nonactivatingPanel],
            backing:     .buffered, defer: false
        )
        p.level = .floating; p.isOpaque = false
        p.backgroundColor = .clear; p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let cv: NSView
        if cfg.blurBackground {
            let vfx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            vfx.material        = .hudWindow
            vfx.blendingMode    = .behindWindow
            vfx.state           = .active
            vfx.appearance      = NSAppearance(named: .darkAqua)
            vfx.wantsLayer      = true
            vfx.layer?.cornerRadius  = 12
            vfx.layer?.masksToBounds = true
            vfx.layer?.borderWidth   = 1
            vfx.layer?.borderColor   = border.cgColor
            // Tint as CALayer sublayer — not removed by subviews.removeAll in redraw
            let tint = CALayer()
            tint.frame           = CGRect(origin: .zero, size: size)
            tint.backgroundColor = bgColor.withAlphaComponent(cfg.backgroundOpacity * 0.6).cgColor
            vfx.layer?.addSublayer(tint)
            cv = vfx
        } else {
            let bg = NSView(frame: NSRect(origin: .zero, size: size))
            bg.wantsLayer = true
            bg.layer?.backgroundColor = bgColor.withAlphaComponent(cfg.backgroundOpacity).cgColor
            bg.layer?.cornerRadius    = 12
            bg.layer?.masksToBounds   = true
            bg.layer?.borderWidth     = 1
            bg.layer?.borderColor     = border.cgColor
            cv = bg
        }
        p.contentView = cv
        return p
    }

    // MARK: - App panel

    private func buildAppPanel() {
        let visible = min(apps.count, Self.maxApps)
        let h = 8 + CGFloat(visible) * Self.rowH + 8
        panel = makePanel(size: CGSize(width: Self.panelW, height: h))
        panel?.orderFrontRegardless()
    }

    private func redraw() {
        guard let cv = panel?.contentView else { return }
        cv.subviews.forEach { $0.removeFromSuperview() }

        let W        = Self.panelW
        let rH       = Self.rowH
        let visible  = min(apps.count, Self.maxApps)
        var startIdx = max(0, selectedIndex - visible / 2)
        startIdx     = min(startIdx, max(0, apps.count - visible))
        let slice    = Array(apps[startIdx ..< min(startIdx + visible, apps.count)])

        for (i, app) in slice.enumerated() {
            let actualIdx  = startIdx + i
            let isSelected = actualIdx == selectedIndex
            let y: CGFloat = 8 + CGFloat(visible - 1 - i) * rH

            // Selection: background + left accent stripe
            if isSelected {
                let hl = NSBox(frame: NSRect(x: 4, y: y, width: W - 8, height: rH - 2))
                hl.boxType = .custom; hl.borderColor = .clear
                hl.fillColor = accent.withAlphaComponent(0.20); hl.cornerRadius = 8
                cv.addSubview(hl)

                let stripe = NSView(frame: NSRect(x: 4, y: y + 4, width: 3, height: rH - 10))
                stripe.wantsLayer = true
                stripe.layer?.backgroundColor = accent.cgColor
                stripe.layer?.cornerRadius    = 1.5
                cv.addSubview(stripe)
            }

            // Number hint / cursor
            let hintStr = cfg.showNumberHints && !isSelected ? "\(i + 1)" : (isSelected ? "▶" : "")
            if !hintStr.isEmpty {
                let hint = NSTextField(labelWithString: hintStr)
                hint.frame     = NSRect(x: 10, y: y + 14, width: 18, height: 16)
                hint.font      = mono; hint.alignment = .right
                hint.textColor = isSelected ? accent : textDim
                cv.addSubview(hint)
            }

            // App icon (24px, vertically centred)
            let iconSz: CGFloat = 24
            let iconX:  CGFloat = 34
            if cfg.showIcons {
                let iv = NSImageView(frame: NSRect(x: iconX, y: y + (rH - iconSz) / 2,
                                                   width: iconSz, height: iconSz))
                iv.image = app.icon; iv.imageScaling = .scaleProportionallyUpOrDown
                cv.addSubview(iv)
            }

            // App name
            let nameX:     CGFloat = cfg.showIcons ? iconX + iconSz + 8 : 34
            let rightColW: CGFloat = 134
            let name = NSTextField(labelWithString: app.localizedName ?? "")
            name.frame     = NSRect(x: nameX, y: y + 14, width: W - nameX - rightColW, height: 16)
            name.font      = mono
            name.textColor = isSelected ? .white : textNormal
            name.lineBreakMode = .byTruncatingTail
            cv.addSubview(name)

            // Right column: dots | memory | [H]
            guard cfg.showWindowDots else { continue }
            let count = windowCounts[app.processIdentifier] ?? 0

            // Dots (●●●●) or em-dash for windowless apps
            let dotsStr = count == 0
                ? "—"
                : String(repeating: "●", count: min(count, 4))
            let dotsClr = count == 0
                ? textDim.withAlphaComponent(0.35)
                : dotGreen.withAlphaComponent(isSelected ? 1.0 : 0.80)
            let dots = NSTextField(labelWithString: dotsStr)
            dots.frame     = NSRect(x: W - 130, y: y + 14, width: 40, height: 16)
            dots.font      = .monospacedSystemFont(ofSize: 10, weight: .regular)
            dots.textColor = dotsClr
            dots.alignment = .right
            cv.addSubview(dots)

            // Memory label (only for apps that have windows)
            if cfg.showMemory, count > 0 {
                let bytes = memoryMap[app.processIdentifier] ?? 0
                let mem   = NSTextField(labelWithString: "· \(formatRSS(bytes))")
                mem.frame     = NSRect(x: W - 88, y: y + 14, width: 52, height: 16)
                mem.font      = .monospacedSystemFont(ofSize: 10, weight: .regular)
                mem.textColor = textDim.withAlphaComponent(isSelected ? 0.90 : 0.60)
                mem.alignment = .right
                cv.addSubview(mem)
            }

            // Hidden badge
            if app.isHidden {
                let badge = NSTextField(labelWithString: "[H]")
                badge.frame     = NSRect(x: W - 34, y: y + 14, width: 28, height: 16)
                badge.font      = .monospacedSystemFont(ofSize: 10, weight: .regular)
                badge.textColor = accent.withAlphaComponent(0.65)
                badge.alignment = .right
                cv.addSubview(badge)
            }
        }
    }

    // MARK: - Window panel

    private static let winHeaderH: CGFloat = 40

    private func buildWindowPanel() {
        let visible = min(axWindows.count, Self.maxWins)
        let h = Self.winHeaderH + 1 + CGFloat(visible) * Self.winRowH + 8
        panel = makePanel(size: CGSize(width: Self.windowW, height: h))
        panel?.orderFrontRegardless()
        redrawWindows()
    }

    private func redrawWindows() {
        guard let cv = panel?.contentView else { return }
        cv.subviews.forEach { $0.removeFromSuperview() }

        let W       = Self.windowW
        let hdrH    = Self.winHeaderH
        let visible = min(axWindows.count, Self.maxWins)
        let totalH  = hdrH + 1 + CGFloat(visible) * Self.winRowH + 8

        // Header: app icon + name (drawn at top = high NSView y)
        let hdrY = totalH - hdrH
        if selectedIndex < apps.count {
            let app = apps[selectedIndex]
            let iv  = NSImageView(frame: NSRect(x:12, y:hdrY+11, width:18, height:18))
            iv.image = app.icon; iv.imageScaling = .scaleProportionallyUpOrDown
            cv.addSubview(iv)
            let lbl = NSTextField(labelWithString: app.localizedName ?? "")
            lbl.frame     = NSRect(x:36, y:hdrY+12, width:W-48, height:16)
            lbl.font      = mono; lbl.textColor = .white
            cv.addSubview(lbl)
        }

        // Separator
        let sep = NSView(frame: NSRect(x:0, y:hdrY-1, width:W, height:1))
        sep.wantsLayer = true; sep.layer?.backgroundColor = border.cgColor
        cv.addSubview(sep)

        // Window rows
        var startIdx = max(0, selectedWindowIndex - visible / 2)
        startIdx     = min(startIdx, max(0, axWindows.count - visible))
        let slice    = Array(axWindows[startIdx ..< min(startIdx + visible, axWindows.count)])

        for (i, win) in slice.enumerated() {
            let actualIdx  = startIdx + i
            let isSelected = actualIdx == selectedWindowIndex
            let y: CGFloat = 8 + CGFloat(visible - 1 - i) * Self.winRowH

            if isSelected {
                let hl = NSBox(frame: NSRect(x:4, y:y, width:W-8, height:Self.winRowH-2))
                hl.boxType = .custom; hl.borderColor = .clear
                hl.fillColor = accent.withAlphaComponent(0.18); hl.cornerRadius = 8
                cv.addSubview(hl)
                let cur = NSTextField(labelWithString: "▶")
                cur.frame = NSRect(x:8, y:y+12, width:16, height:16)
                cur.font = mono; cur.textColor = accent
                cv.addSubview(cur)
            }

            let lbl = NSTextField(labelWithString: win.title)
            lbl.frame        = NSRect(x:30, y:y+12, width:W-42, height:16)
            lbl.font         = mono
            lbl.textColor    = isSelected ? .white : textNormal
            lbl.lineBreakMode = .byTruncatingMiddle
            cv.addSubview(lbl)
        }
    }

    // MARK: - Search panel

    // Fixed-height panel: always room for maxSrch results
    private static var searchPanelH: CGFloat {
        srchQueryH + 1 + CGFloat(maxSrch) * srchRowH + 8
    }

    private func buildSearchPanel() {
        let h = Self.searchPanelH
        panel = makePanel(size: CGSize(width: Self.searchW, height: h))
        panel?.orderFrontRegardless()
        redrawSearch()
    }

    private func redrawSearch() {
        guard let cv = panel?.contentView else { return }
        cv.subviews.forEach { $0.removeFromSuperview() }

        let W    = Self.searchW
        let h    = Self.searchPanelH
        let qH   = Self.srchQueryH
        let rH   = Self.srchRowH
        let maxR = Self.maxSrch

        // Query row sits at the top (high NSView y)
        let qY = h - qH
        let prompt = NSTextField(labelWithString: "> \(searchQuery)_")
        prompt.frame     = NSRect(x:12, y:qY+11, width:W-24, height:18)
        prompt.font      = mono; prompt.textColor = accent
        cv.addSubview(prompt)

        // Separator
        let sep = NSView(frame: NSRect(x:0, y:qY-1, width:W, height:1))
        sep.wantsLayer = true; sep.layer?.backgroundColor = border.cgColor
        cv.addSubview(sep)

        // Empty state
        if filteredResults.isEmpty {
            let empty = NSTextField(labelWithString: searchQuery.isEmpty ? "type to search windows" : "no results")
            empty.frame     = NSRect(x:16, y:h - qH - 1 - rH + 12, width:W-32, height:16)
            empty.font      = mono; empty.textColor = textDim
            cv.addSubview(empty)
            return
        }

        // Results: draw up to maxSrch from top of results area downward
        let visible  = min(filteredResults.count, maxR)
        var startIdx = max(0, selectedResultIndex - visible / 2)
        startIdx     = min(startIdx, max(0, filteredResults.count - visible))
        let slice    = Array(filteredResults[startIdx ..< min(startIdx + visible, filteredResults.count)])
        // Results area top y (NSView): qY - 1 (below separator)
        // Slot 0 (top): qY - 1 - rH
        // Slot i: qY - 1 - (i+1)*rH

        for (i, result) in slice.enumerated() {
            let actualIdx  = startIdx + i
            let isSelected = actualIdx == selectedResultIndex
            let y: CGFloat = qY - 1 - CGFloat(i + 1) * rH

            if isSelected {
                let hl = NSBox(frame: NSRect(x:4, y:y, width:W-8, height:rH-2))
                hl.boxType = .custom; hl.borderColor = .clear
                hl.fillColor = accent.withAlphaComponent(0.18); hl.cornerRadius = 8
                cv.addSubview(hl)
            }

            let iv = NSImageView(frame: NSRect(x:12, y:y+11, width:18, height:18))
            iv.image = result.icon; iv.imageScaling = .scaleProportionallyUpOrDown
            cv.addSubview(iv)

            let titleLbl = NSTextField(labelWithString: result.title)
            titleLbl.frame        = NSRect(x:36, y:y+12, width:W-140, height:16)
            titleLbl.font         = mono
            titleLbl.textColor    = isSelected ? .white : textNormal
            titleLbl.lineBreakMode = .byTruncatingMiddle
            cv.addSubview(titleLbl)

            let appLbl = NSTextField(labelWithString: "· \(result.appName)")
            appLbl.frame     = NSRect(x:W-112, y:y+12, width:104, height:16)
            appLbl.font      = NSFont(name: "SF Mono", size: CGFloat(max(cfg.fontSize - 1, 10)))
                ?? .monospacedSystemFont(ofSize: CGFloat(max(cfg.fontSize - 1, 10)), weight: .regular)
            appLbl.textColor = isSelected ? textNormal : textDim
            appLbl.alignment = .right
            cv.addSubview(appLbl)
        }
    }
}

// MARK: - Event Tap

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = gEventTap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passRetained(event)
    }

    let flags     = event.flags
    let keyCode   = event.getIntegerValueField(.keyboardEventKeycode)
    let cmdDown   = flags.contains(.maskCommand)
    let shiftDown = flags.contains(.maskShift)
    let altDown   = flags.contains(.maskAlternate)

    // ⌥Tab — last-app toggle (global, no UI)
    if type == .keyDown, keyCode == kTab, altDown, !cmdDown {
        DispatchQueue.main.async { gPreviousApp?.activate(options: []) }
        return nil
    }

    // ⌘Tab / ⌘⇧Tab
    if type == .keyDown, keyCode == kTab, cmdDown {
        DispatchQueue.main.async {
            if      switcher.searchMode { switcher.advanceSearch(forward: !shiftDown)  }
            else if switcher.windowMode { switcher.advanceWindow(forward: !shiftDown)  }
            else                        { switcher.showOrAdvance(forward: !shiftDown)  }
        }
        return nil
    }

    // Cmd released — confirm (disabled in search mode so user can type freely)
    if type == .flagsChanged, !cmdDown, switcher.isVisible, !switcher.searchMode {
        DispatchQueue.main.async { switcher.confirmCurrent() }
    }

    guard type == .keyDown, switcher.isVisible else {
        return Unmanaged.passRetained(event)
    }

    // Escape — back or cancel
    if keyCode == kEscape {
        DispatchQueue.main.async {
            if      switcher.searchMode { switcher.exitSearchMode()  }
            else if switcher.windowMode { switcher.exitWindowMode()  }
            else                        { switcher.dismiss()         }
        }
        return nil
    }

    // Backspace in search mode
    if keyCode == kBackspace, switcher.searchMode {
        DispatchQueue.main.async { switcher.deleteSearchChar() }
        return nil
    }

    // ⌘Return — confirm search result
    if keyCode == kReturn, cmdDown, switcher.searchMode {
        DispatchQueue.main.async { switcher.confirmCurrent() }
        return nil
    }

    guard cmdDown else { return Unmanaged.passRetained(event) }

    // ⌘/ — enter global window search
    if keyCode == kSlash, !switcher.windowMode, !switcher.searchMode {
        DispatchQueue.main.async { switcher.enterSearchMode() }
        return nil
    }

    // ⌘⇧H — hide selected app
    if keyCode == kH, shiftDown, !switcher.windowMode, !switcher.searchMode {
        DispatchQueue.main.async { switcher.hideSelected() }
        return nil
    }

    // j/k/h/l navigation — works across all modes
    if (keyCode == kH || keyCode == kK), !shiftDown {
        DispatchQueue.main.async {
            if      switcher.searchMode { switcher.advanceSearch(forward: false)  }
            else if switcher.windowMode { switcher.advanceWindow(forward: false)  }
            else                        { switcher.showOrAdvance(forward: false)  }
        }
        return nil
    }
    if keyCode == kL || keyCode == kJ {
        DispatchQueue.main.async {
            if      switcher.searchMode { switcher.advanceSearch(forward: true)   }
            else if switcher.windowMode { switcher.advanceWindow(forward: true)   }
            else                        { switcher.showOrAdvance(forward: true)   }
        }
        return nil
    }

    // Space — enter window mode (or open new window for ghost app)
    if keyCode == kSpace, !switcher.windowMode, !switcher.searchMode {
        DispatchQueue.main.async { switcher.enterWindowMode() }
        return nil
    }

    // ⌘1–⌘9 — jump to numbered slot (app mode only)
    if let slot = kNumberSlots[keyCode], !switcher.windowMode, !switcher.searchMode {
        DispatchQueue.main.async { switcher.jumpToSlot(slot) }
        return nil
    }

    // Search mode: append typed character to query
    if switcher.searchMode, let ch = keycodeToChar[keyCode] {
        DispatchQueue.main.async { switcher.appendSearchChar(ch) }
        return nil
    }

    // App mode: first-letter jump (any unbound letter key)
    if !switcher.windowMode, !switcher.searchMode,
       let ch = keycodeToChar[keyCode], ch.isLetter {
        DispatchQueue.main.async { switcher.firstLetterJump(char: ch) }
        return nil
    }

    return Unmanaged.passRetained(event)
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_: Notification) {
        configManager.load()
        buildMenuBar()
        installEventTap()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        gCurrentApp = NSWorkspace.shared.frontmostApplication
    }

    @objc private func appDidActivate(_ note: Notification) {
        guard let newApp = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              newApp.activationPolicy == .regular,
              newApp.processIdentifier != gCurrentApp?.processIdentifier else { return }
        gPreviousApp = gCurrentApp
        gCurrentApp  = newApp
    }

    private func buildMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.title = "⌘"
        let menu = NSMenu()
        menu.addItem(withTitle: "Flit", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Config: ~/.config/flit/flit.json", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
    }

    private func installEventTap() {
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask,
            callback: tapCallback, userInfo: nil
        ) else { promptForAccessibility(); return }
        gEventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func promptForAccessibility() {
        let alert = NSAlert()
        alert.messageText     = "Accessibility Permission Required"
        alert.informativeText = "Flit needs Accessibility access to intercept ⌘Tab.\n\nOpen System Settings → Privacy & Security → Accessibility and enable Flit, then relaunch."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Quit")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

let app      = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
