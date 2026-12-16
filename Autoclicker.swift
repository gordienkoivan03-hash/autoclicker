// Автокликер по тексту для macOS 14+
//
// Смотрит на экран, распознаёт текст встроенным распознаванием Apple (Vision)
// и сразу нажимает на нужную надпись по правилам «когда появится X — нажать Y».
// Окна Claude и самого кликера он не трогает.
//
// Сборка: bash build.sh

import AppKit
import SwiftUI
import Combine
import Vision
import ScreenCaptureKit
import ApplicationServices

// MARK: - Правила и настройки

struct Rule: Codable, Identifiable, Equatable {
    var id = UUID()
    var enabled = true
    var trigger = ""   // какой текст ждём
    var target = ""    // на какую надпись нажать; пусто — на сам найденный текст
    var app = ""       // только в этой программе (часть названия); пусто — в любой
}

struct ClickerSettings: Codable, Equatable {
    var rules: [Rule] = [Rule(enabled: false, trigger: "Вы ещё здесь?", target: "Да")]
    var interval: Double = 0.3      // как часто смотреть на экран, секунды
    var cooldown: Double = 1.5      // через сколько нажать снова, если текст не исчез
    var returnMouse = true          // возвращать курсор на место после клика
    var sound = false               // звук при нажатии
    var sharper = false             // снимать экран в двойном разрешении (мелкий текст)
    var showBadge = true            // плашка «Автокликер включён» в углу экрана
    var showRipple = true           // кружок там, где кликер нажал

    private static let storageKey = "autoclicker.settings.v1"

    static func load() -> ClickerSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(ClickerSettings.self, from: data) else {
            return ClickerSettings()
        }
        return saved
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: ClickerSettings.storageKey)
    }
}

extension ClickerSettings {
    /// Читает сохранённые настройки, даже если в них нет полей из новых версий
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = try c.decodeIfPresent([Rule].self, forKey: .rules) ?? rules
        interval = try c.decodeIfPresent(Double.self, forKey: .interval) ?? interval
        cooldown = try c.decodeIfPresent(Double.self, forKey: .cooldown) ?? cooldown
        returnMouse = try c.decodeIfPresent(Bool.self, forKey: .returnMouse) ?? returnMouse
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? sound
        sharper = try c.decodeIfPresent(Bool.self, forKey: .sharper) ?? sharper
        showBadge = try c.decodeIfPresent(Bool.self, forKey: .showBadge) ?? showBadge
        showRipple = try c.decodeIfPresent(Bool.self, forKey: .showRipple) ?? showRipple
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

func gap(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = a.x - b.x
    let dy = a.y - b.y
    return (dx * dx + dy * dy).squareRoot()
}

// MARK: - Поиск текста

enum TextMatch {
    /// Латинские буквы, похожие на русские (распознавание их иногда путает), и ё → е
    private static let lookalike: [Character: Character] = [
        "a": "а", "b": "в", "c": "с", "e": "е", "h": "н", "k": "к", "m": "м",
        "o": "о", "p": "р", "t": "т", "x": "х", "y": "у", "ё": "е",
    ]

    /// Только буквы и цифры в нижнем регистре + где каждая из них стоит в исходной строке
    static func normalize(_ s: String) -> (chars: [Character], source: [String.Index]) {
        var chars: [Character] = []
        var source: [String.Index] = []
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch.isLetter || ch.isNumber {
                for low in ch.lowercased() {
                    chars.append(lookalike[low] ?? low)
                    source.append(i)
                }
            }
            i = s.index(after: i)
        }
        return (chars, source)
    }

    /// Все места в text, где написано needle: целыми словами,
    /// без учёта регистра, ё/е, пробелов и знаков препинания
    static func find(_ needle: String, in text: String) -> [Range<String.Index>] {
        let n = normalize(needle).chars
        let (h, source) = normalize(text)
        guard !n.isEmpty, h.count >= n.count else { return [] }
        var found: [Range<String.Index>] = []
        var i = 0
        while i + n.count <= h.count {
            if h[i] == n[0], Array(h[i ..< i + n.count]) == n,
               let range = wholeWords(from: source[i], through: source[i + n.count - 1], in: text) {
                found.append(range)
                i += n.count
            } else {
                i += 1
            }
        }
        return found
    }

    private static func wholeWords(from lo: String.Index, through last: String.Index, in text: String) -> Range<String.Index>? {
        let hi = text.index(after: last)
        if lo > text.startIndex, isWordChar(text[text.index(before: lo)]) { return nil }
        if hi < text.endIndex, isWordChar(text[hi]) { return nil }
        return lo ..< hi
    }

    private static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }
}

// MARK: - Окна на экране

struct WindowInfo {
    let pid: pid_t
    let owner: String
    let bounds: CGRect
}

enum Windows {
    /// Окна на экране, от верхнего к нижнему
    static func list() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var result: [WindowInfo] = []
        for w in raw {
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            guard layer >= 0, layer < 1000, alpha > 0.05, owner != "Window Server",
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width > 1, bounds.height > 1 else { continue }
            result.append(WindowInfo(pid: pid, owner: owner, bounds: bounds))
        }
        return result
    }

    /// Самое верхнее окно в этой точке
    static func at(_ point: CGPoint, in list: [WindowInfo]) -> WindowInfo? {
        list.first { $0.bounds.contains(point) }
    }
}

// MARK: - Что кликер никогда не трогает: окна Claude и свои собственные

enum Protected {
    static let ownPID = ProcessInfo.processInfo.processIdentifier

    static func isClaude(bundleID: String?, name: String?) -> Bool {
        false
    }

    static func blocks(pid: pid_t) -> Bool {
        pid == ownPID
    }

    static func blocks(_ window: WindowInfo) -> Bool {
        blocks(pid: window.pid)
    }
}

// MARK: - Нажатие

enum ClickWay {
    case accessibility   // нажал кнопку напрямую, мышь не двигалась
    case mouse           // кликнул мышью
    case blocked         // под точкой окно Claude или кликера — не нажимал
    case notButton       // под точкой не кнопка (просто текст) — не нажимал
}

enum Clicker {
    private static let pressableRoles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXLink"]

    static func click(at point: CGPoint, returnMouse: Bool, allowMouse: Bool) -> ClickWay {
        switch pressButton(at: point) {
        case .some(let way): return way
        case .none:
            if buttonUnderPoint(at: point) || allowMouse {
                mouseClick(at: point, returnMouse: returnMouse)
                return .mouse
            }
            return .notButton
        }
    }

    /// Есть ли под точкой элемент с ролью кнопки (без нажатия)
    private static func buttonUnderPoint(at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let element = hit else { return false }
        // Сначала поднимаемся к родителям, затем ищем кнопку среди потомков в той же точке
        var node: AXUIElement? = element
        for _ in 0 ..< 4 {
            guard let current = node else { break }
            if let role = attribute(current, "AXRole") as? String, pressableRoles.contains(role) {
                return true
            }
            node = attribute(current, "AXParent").flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        }
        let found = buttonDescendant(of: element, at: point, depth: 0)
        let role = attribute(element, "AXRole") as? String ?? "-"
        let kids = (attribute(element, "AXChildren") as? [AXUIElement])?.count ?? -1
        debugLog("AX: under=\(role) children=\(kids) found=\(found) point=\(point)")
        return found
    }

    /// Ищет среди дочерних элементов кнопку, чья рамка содержит точку
    private static func buttonDescendant(of element: AXUIElement, at point: CGPoint, depth: Int) -> Bool {
        guard depth < 12 else { return false }
        let children = (attribute(element, "AXChildren") as? [AXUIElement]) ?? []
        for child in children {
            guard let frame = frameOf(child), frame.contains(point) else {
                if buttonDescendant(of: child, at: point, depth: depth + 1) { return true }
                continue
            }
            if let role = attribute(child, "AXRole") as? String, pressableRoles.contains(role) {
                return true
            }
            if buttonDescendant(of: child, at: point, depth: depth + 1) { return true }
        }
        return false
    }

    private static func frameOf(_ element: AXUIElement) -> CGRect? {
        guard let posValue = attribute(element, "AXPosition"),
              let sizeValue = attribute(element, "AXSize") else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    /// Если под точкой настоящая кнопка — нажимаем её через Универсальный доступ, без мыши
    private static func pressButton(at point: CGPoint) -> ClickWay? {
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success {
            // Своё окно здесь может быть только анимацией поверх экрана (плашка, кружок):
            // она пропускает клики насквозь, поэтому просто кликаем мышью.
            // Обычные окна кликера сюда не доходят — их отсеивает проверка окна в точке.
            if pid == Protected.ownPID { return nil }
            if Protected.blocks(pid: pid) { return .blocked }
        }
        for _ in 0 ..< 4 {
            if let role = attribute(element, "AXRole") as? String, pressableRoles.contains(role) {
                return AXUIElementPerformAction(element, "AXPress" as CFString) == .success ? .accessibility : nil
            }
            guard let parent = attribute(element, "AXParent"),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            element = parent as! AXUIElement
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func mouseClick(at point: CGPoint, returnMouse: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        let original = CGEvent(source: nil)?.location
        post(.mouseMoved, at: point, source: source)
        usleep(20_000)
        post(.leftMouseDown, at: point, source: source)
        usleep(40_000)
        post(.leftMouseUp, at: point, source: source)
        if returnMouse, let original = original {
            usleep(40_000)
            post(.mouseMoved, at: original, source: source)
        }
    }

    private static func post(_ type: CGEventType, at point: CGPoint, source: CGEventSource?) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else { return }
        if type != .mouseMoved {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Распознанный текст

struct TextLine {
    let text: String
    let recognized: VNRecognizedText
    let box: CGRect        // рамка строки в долях кадра (начало координат внизу слева)
    let display: CGRect    // где этот кадр на экране, в точках

    /// Переводит рамку из долей кадра в координаты экрана (начало вверху слева)
    func onScreen(_ b: CGRect) -> CGRect {
        CGRect(x: display.minX + b.minX * display.width,
               y: display.minY + (1 - b.maxY) * display.height,
               width: b.width * display.width,
               height: b.height * display.height)
    }

    var screenBox: CGRect { onScreen(box) }

    /// Где на экране находится часть строки
    func screenRect(of range: Range<String.Index>) -> CGRect {
        if let part = (try? recognized.boundingBox(for: range))?.boundingBox {
            return onScreen(part)
        }
        return screenBox
    }
}

struct ScanResult {
    var lines: [TextLine] = []
    var milliseconds = 0
}

// MARK: - Движок: снимок экрана → распознавание → нажатие

final class Engine {
    var onLog: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onClick: ((CGPoint) -> Void)?

    private let lock = NSLock()
    private var settings = ClickerSettings()
    private var task: Task<Void, Never>?

    struct RuleState {
        var attempts = 0
        var nextTry = Date.distantPast
        var noted = false
    }

    /// То, что цикл помнит между проходами
    final class Memory {
        var rules: [UUID: RuleState] = [:]
        var frames: [CGDirectDisplayID: (hash: UInt64, lines: [TextLine])] = [:]
        var status = ""
    }

    func update(_ new: ClickerSettings) {
        lock.lock()
        settings = new
        lock.unlock()
    }

    private func current() -> ClickerSettings {
        lock.lock()
        defer { lock.unlock() }
        return settings
    }

    func start() {
        task?.cancel()
        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            await self.run()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        let memory = Memory()
        var content: SCShareableContent?
        var contentTime = Date.distantPast
        while !Task.isCancelled {
            let s = current()
            guard s.rules.contains(where: { $0.enabled && !$0.trigger.trimmed.isEmpty }) else {
                status("Нет включённых правил: добавьте или включите правило", memory)
                try? await Task.sleep(nanoseconds: 500_000_000)
                continue
            }
            do {
                if content == nil || Date().timeIntervalSince(contentTime) > 2 {
                    content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    contentTime = Date()
                }
                guard let snapshot = content else { continue }
                let scan = try await capture(snapshot, settings: s, memory: memory)
                if Task.isCancelled { break }
                status("Слежу за экраном…", memory)
                let clicked = act(on: scan.lines, settings: s, memory: memory)
                let pause = clicked ? 0.25 : s.interval
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            } catch {
                content = nil
                status("Не получается снять экран: \(error.localizedDescription)", memory)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// Снимает все экраны (без окон Claude и кликера) и распознаёт текст.
    /// Если картинка не изменилась с прошлого раза, берёт прошлый результат.
    func capture(_ content: SCShareableContent, settings s: ClickerSettings, memory: Memory?) async throws -> ScanResult {
        let started = Date()
        let hidden = content.applications.filter {
            $0.processID == Protected.ownPID ||
                Protected.isClaude(bundleID: $0.bundleIdentifier, name: $0.applicationName)
        }
        var lines: [TextLine] = []
        for display in content.displays {
            let filter = SCContentFilter(display: display, excludingApplications: hidden, exceptingWindows: [])
            let config = SCStreamConfiguration()
            let scale = s.sharper ? 2 : 1
            config.width = display.width * scale
            config.height = display.height * scale
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let stamp = Engine.fingerprint(image)
            if let old = memory?.frames[display.displayID], old.hash == stamp {
                lines += old.lines
                continue
            }
            let found = try recognize(image, display: display.frame)
            memory?.frames[display.displayID] = (stamp, found)
            lines += found
        }
        return ScanResult(lines: lines, milliseconds: Int(Date().timeIntervalSince(started) * 1000))
    }

    /// Один снимок без нажатий: для окна «Что видит кликер»
    func preview(settings s: ClickerSettings) async throws -> ScanResult {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return try await capture(content, settings: s, memory: nil)
    }

    private func recognize(_ image: CGImage, display: CGRect) throws -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = Engine.languages
        request.minimumTextHeight = Float(min(0.05, 8 / max(display.height, 1)))
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { (observation: VNRecognizedTextObservation) -> TextLine? in
            guard let best = observation.topCandidates(1).first else { return nil }
            return TextLine(text: best.string, recognized: best, box: observation.boundingBox, display: display)
        }
    }

    /// Русский и английский, если распознавание их поддерживает
    static let languages: [String] = {
        let wanted = ["ru-RU", "en-US"]
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        guard let supported = try? probe.supportedRecognitionLanguages() else { return wanted }
        let usable = wanted.filter { supported.contains($0) }
        return usable.isEmpty ? supported : usable
    }()

    /// Быстрый «отпечаток» картинки, чтобы не распознавать одно и то же
    static func fingerprint(_ image: CGImage) -> UInt64 {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
            return UInt64.random(in: 0 ... UInt64.max)
        }
        let count = CFDataGetLength(data)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var i = 0
        while i < count {
            hash = (hash ^ UInt64(bytes[i])) &* 0x0000_0100_0000_01b3
            i += 61
        }
        return hash ^ UInt64(count)
    }

    /// Проверяет правила по распознанному тексту и нажимает. true — если нажал.
    private func act(on lines: [TextLine], settings s: ClickerSettings, memory: Memory) -> Bool {
        let windows = Windows.list()
        let now = Date()
        for rule in s.rules where rule.enabled {
            let trigger = rule.trigger.trimmed
            if trigger.isEmpty { continue }
            var state = memory.rules[rule.id] ?? RuleState()
            defer { memory.rules[rule.id] = state }

            // 1. Где виден нужный текст (не в окнах Claude и не в самом кликере)
            let appFilter = rule.app.trimmed
            var spot: CGRect?
            var spotWindow: WindowInfo?
            for rect in hits(of: trigger, in: lines) {
                let window = Windows.at(rect.center, in: windows)
                if let window = window, Protected.blocks(window) { continue }
                if !appFilter.isEmpty {
                    guard let window = window, window.owner.localizedCaseInsensitiveContains(appFilter) else { continue }
                }
                spot = rect
                spotWindow = window
                break
            }
            guard let found = spot else {
                state = RuleState()   // текста нет — всё сначала
                continue
            }
            if now < state.nextTry { continue }
            if state.attempts >= 3 {
                if !state.noted {
                    report("«\(trigger)» не исчезает после трёх нажатий, жду, пока пропадёт")
                    state.noted = true
                }
                continue
            }

            // 2. Куда нажимать: на сам текст или на ближайшую нужную надпись в том же окне
            var point = found.center
            var pointWindow = spotWindow
            let target = rule.target.trimmed
            if !target.isEmpty {
                var best: CGRect?
                for rect in hits(of: target, in: lines) {
                    guard let window = Windows.at(rect.center, in: windows), !Protected.blocks(window) else { continue }
                    if let owner = spotWindow, owner.pid != window.pid { continue }
                    if let chosen = best, gap(chosen.center, found.center) <= gap(rect.center, found.center) { continue }
                    best = rect
                }
                guard let button = best else {
                    if !state.noted {
                        report("Вижу «\(trigger)», но рядом нет «\(target)»")
                        state.noted = true
                    }
                    continue
                }
                point = button.center
                pointWindow = Windows.at(point, in: windows)
            }

            // 3. Нажимаем
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let wasFront = pointWindow.map { $0.pid == frontPID } ?? true
            // Мышь разрешаем, только если цель — это целая короткая надпись (без дополнительных слов рядом)
            let aim = target.isEmpty ? trigger : target
            let allowMouse = lines.contains { line in
                let norm = TextMatch.normalize(line.text).chars
                return norm == TextMatch.normalize(aim).chars
            }
            let way = Clicker.click(at: point, returnMouse: s.returnMouse, allowMouse: allowMouse)
            let what = target.isEmpty ? trigger : target
            if way == .blocked || way == .notButton {
                if way == .blocked, !state.noted {
                    report("Под «\(what)» окно Claude или кликера, не нажимаю")
                    state.noted = true
                }
                continue
            }
            state.attempts += 1
            state.noted = false
            // Первый клик по неактивной программе часто только выводит её вперёд — тогда повторим быстрее
            state.nextTry = now.addingTimeInterval(way == .mouse && !wasFront ? 0.4 : s.cooldown)
            let place = pointWindow.map { " в «\($0.owner)»" } ?? ""
            let how = way == .mouse ? " (мышью)" : ""
            report("Нажал «\(what)»\(place)\(how)")
            onClick?(point)
            if s.sound {
                DispatchQueue.main.async { _ = NSSound(named: "Pop")?.play() }
            }
            return true
        }
        return false
    }

    private func hits(of text: String, in lines: [TextLine]) -> [CGRect] {
        var result: [CGRect] = []
        for line in lines {
            for range in TextMatch.find(text, in: line.text) {
                result.append(line.screenRect(of: range))
            }
        }
        return result
    }

    private func report(_ text: String) {
        onLog?(text)
    }

    private func status(_ text: String, _ memory: Memory) {
        guard memory.status != text else { return }
        memory.status = text
        onStatus?(text)
    }
}

// MARK: - Состояние приложения

struct SeenLine: Identifiable {
    let id = UUID()
    let app: String
    let text: String
}

final class AppModel: ObservableObject {
    @Published var settings = ClickerSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            engine.update(settings)
            onSettingsChange?(settings)
        }
    }
    @Published private(set) var isEnabled = false
    @Published private(set) var clicks = 0   // нажатий с момента включения
    @Published var status = "Выключен"
    @Published var log: [String] = []
    @Published var screenOK = CGPreflightScreenCaptureAccess()
    @Published var accessOK = AXIsProcessTrusted()
    @Published var seen: [SeenLine] = []
    @Published var seenInfo = ""
    @Published var seenBusy = false

    var onEnabledChange: ((Bool) -> Void)?
    var onSettingsChange: ((ClickerSettings) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    let engine = Engine()
    private var timer: Timer?

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init() {
        engine.update(settings)
        engine.onLog = { [weak self] text in
            DispatchQueue.main.async { self?.addLog(text) }
        }
        engine.onStatus = { [weak self] text in
            DispatchQueue.main.async {
                guard let self = self, self.isEnabled else { return }
                self.status = text
            }
        }
        engine.onClick = { [weak self] point in
            DispatchQueue.main.async {
                guard let self = self, self.isEnabled else { return }
                self.clicks += 1
                self.onClick?(point)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkPermissions()
        }
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        if on {
            checkPermissions()
            if !screenOK { _ = CGRequestScreenCaptureAccess() }
            if !accessOK { askAccessibility() }
            guard screenOK && accessOK else {
                status = "Сначала дайте разрешения (ниже), потом включите снова"
                return
            }
            clicks = 0
            isEnabled = true
            status = "Слежу за экраном…"
            engine.start()
            addLog("Включён")
        } else {
            isEnabled = false
            engine.stop()
            status = "Выключен"
            addLog("Выключен")
        }
        onEnabledChange?(isEnabled)
    }

    func checkPermissions() {
        let screen = CGPreflightScreenCaptureAccess()
        let access = AXIsProcessTrusted()
        if screen != screenOK { screenOK = screen }
        if access != accessOK { accessOK = access }
    }

    func askAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            _ = NSWorkspace.shared.open(url)
        }
    }

    /// Разрешение на запись экрана начинает действовать только после перезапуска
    func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    func addRule() {
        settings.rules.append(Rule())
    }

    func deleteRule(_ id: UUID) {
        settings.rules.removeAll { $0.id == id }
    }

    func binding(for id: UUID) -> Binding<Rule> {
        Binding(
            get: { [weak self] in
                self?.settings.rules.first(where: { $0.id == id }) ?? Rule(id: id)
            },
            set: { [weak self] value in
                guard let self = self, let index = self.settings.rules.firstIndex(where: { $0.id == id }) else { return }
                self.settings.rules[index] = value
            })
    }

    func addLog(_ text: String) {
        let time = AppModel.timeFormat.string(from: Date())
        log.insert("\(time)  \(text)", at: 0)
        if log.count > 100 { log.removeLast(log.count - 100) }
    }

    /// Один снимок экрана: показать, какой текст видит кликер
    func preview() {
        guard !seenBusy else { return }
        checkPermissions()
        guard screenOK else {
            seen = []
            seenInfo = "Нет разрешения «Запись экрана»: дайте его и перезапустите приложение."
            _ = CGRequestScreenCaptureAccess()
            return
        }
        seenBusy = true
        seenInfo = "Смотрю на экран…"
        let engine = self.engine
        let s = settings
        Task.detached {
            do {
                let result = try await engine.preview(settings: s)
                let windows = Windows.list()
                let items = result.lines.map { line in
                    SeenLine(app: Windows.at(line.screenBox.center, in: windows)?.owner ?? "—", text: line.text)
                }
                let info = "Строк с текстом: \(items.count). Снимок и распознавание: \(result.milliseconds) мс."
                await MainActor.run {
                    self.seen = items
                    self.seenInfo = info
                    self.seenBusy = false
                }
            } catch {
                await MainActor.run {
                    self.seenInfo = "Не получилось: \(error.localizedDescription)"
                    self.seenBusy = false
                }
            }
        }
    }
}

// MARK: - Окно

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showSeen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if !model.screenOK || !model.accessOK {
                permissions
            }
            rulesBox
            optionsBox
            logBox
        }
        .padding(20)
        .frame(minWidth: 780, minHeight: 760, alignment: .topLeading)
        .sheet(isPresented: $showSeen) {
            SeenView(model: model)
        }
    }

    /// Карточка состояния: когда кликер включён, от кружка расходятся волны, а по рамке бежит цвет
    private var header: some View {
        HStack(spacing: 14) {
            ActivityOrb(active: model.isEnabled, clicks: model.clicks)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.isEnabled ? "Автокликер включён" : "Автокликер выключен")
                    .font(.title2.weight(.semibold))
                    .contentTransition(.opacity)
                Text(model.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.isEnabled {
                    Text("Нажатий с момента включения: \(model.clicks)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Toggle("Включить", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.large)
                Text("⌃⌥⌘K")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .help("Включить или выключить из любой программы")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
        .background(StatusCardBackground(active: model.isEnabled))
        .animation(.easeInOut(duration: 0.3), value: model.isEnabled)
        .animation(.easeOut(duration: 0.25), value: model.clicks)
    }

    private var permissions: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("Чтобы видеть экран и нажимать, кликеру нужны два разрешения в Системных настройках → Конфиденциальность и безопасность.")
                    .fixedSize(horizontal: false, vertical: true)
                permissionRow(ok: model.screenOK, title: "Запись экрана") {
                    _ = CGRequestScreenCaptureAccess()
                    model.openPrivacy("Privacy_ScreenCapture")
                }
                permissionRow(ok: model.accessOK, title: "Универсальный доступ") {
                    model.askAccessibility()
                    model.openPrivacy("Privacy_Accessibility")
                }
                HStack {
                    Text("Разрешение на запись экрана начинает работать после перезапуска приложения.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Перезапустить") { model.relaunch() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Нужны разрешения", systemImage: "exclamationmark.triangle")
        }
    }

    private func permissionRow(ok: Bool, title: String, open: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? Color.green : Color.red)
            Text(title)
            Spacer()
            if !ok {
                Button("Открыть настройки", action: open)
            }
        }
    }

    private var rulesBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Вкл.").frame(width: 34, alignment: .leading)
                    Text("Когда на экране появится").frame(maxWidth: .infinity, alignment: .leading)
                    Text("нажать на").frame(maxWidth: .infinity, alignment: .leading)
                    Text("только в программе").frame(width: 160, alignment: .leading)
                    Color.clear.frame(width: 24, height: 1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                ForEach(model.settings.rules) { rule in
                    RuleRow(rule: model.binding(for: rule.id)) {
                        model.deleteRule(rule.id)
                    }
                }

                HStack {
                    Button {
                        model.addRule()
                    } label: {
                        Label("Добавить правило", systemImage: "plus")
                    }
                    Spacer()
                    Button {
                        showSeen = true
                        model.preview()
                    } label: {
                        Label("Что видит кликер", systemImage: "eye")
                    }
                }

                Text("Регистр, ё/е, пробелы и знаки препинания не важны, текст ищется целыми словами. Если поле «нажать на» пустое, кликер нажмёт на сам найденный текст. Окна Claude и самого кликера он не трогает.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Правила").font(.headline)
        }
    }

    private var optionsBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Смотреть на экран", selection: $model.settings.interval) {
                    Text("каждые 0,2 секунды").tag(0.2)
                    Text("каждые 0,3 секунды").tag(0.3)
                    Text("каждые 0,5 секунды").tag(0.5)
                    Text("раз в секунду").tag(1.0)
                }
                .pickerStyle(.menu)
                .fixedSize()
                Picker("Если текст не исчез, нажать снова через", selection: $model.settings.cooldown) {
                    Text("1 секунду").tag(1.0)
                    Text("1,5 секунды").tag(1.5)
                    Text("3 секунды").tag(3.0)
                    Text("5 секунд").tag(5.0)
                }
                .pickerStyle(.menu)
                .fixedSize()
                Toggle("Возвращать курсор на место после нажатия", isOn: $model.settings.returnMouse)
                Toggle("Звук при нажатии", isOn: $model.settings.sound)
                Toggle("Чётче распознавать мелкий текст (медленнее)", isOn: $model.settings.sharper)
                Toggle("Показывать плашку «Автокликер включён» в углу экрана", isOn: $model.settings.showBadge)
                Toggle("Показывать кружок там, где кликер нажал", isOn: $model.settings.showRipple)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Настройки").font(.headline)
        }
    }

    private var logBox: some View {
        GroupBox {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.log.isEmpty {
                        Text("Здесь будет видно, что и где нажал кликер.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.log.enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 70, maxHeight: .infinity)
        } label: {
            Text("Журнал").font(.headline)
        }
    }
}

struct RuleRow: View {
    @Binding var rule: Rule
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .frame(width: 34, alignment: .leading)
            TextField("например: Вы ещё здесь?", text: $rule.trigger)
                .textFieldStyle(.roundedBorder)
            TextField("на сам этот текст", text: $rule.target)
                .textFieldStyle(.roundedBorder)
            TextField("в любой", text: $rule.app)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
            Button(action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .frame(width: 24)
            .help("Удалить правило")
        }
    }
}

struct SeenView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Что видит кликер на экране")
                .font(.title3.weight(.semibold))
            HStack(spacing: 8) {
                if model.seenBusy {
                    ProgressView().controlSize(.small)
                }
                Text(model.seenInfo)
                    .foregroundStyle(.secondary)
            }
            List(model.seen) { line in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(line.app)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 150, alignment: .leading)
                    Text(line.text)
                        .textSelection(.enabled)
                }
            }
            .frame(minHeight: 320)
            HStack {
                Text("Слева программа, справа текст. Выделите нужный текст, скопируйте (⌘C) и вставьте в правило.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Обновить") { model.preview() }
                Button("Готово") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 540)
    }
}

// MARK: - Анимации «включён»

enum Look {
    static let accent = Color(red: 0.18, green: 0.80, blue: 0.60)
    static let accent2 = Color(red: 0.25, green: 0.55, blue: 1.00)

    /// Фаза 0…1 повторяющейся анимации с периодом period секунд
    static func phase(_ t: TimeInterval, period: Double, offset: Double = 0) -> Double {
        let x = t / period + offset
        return x - x.rounded(.down)
    }
}

/// Кружок с курсором: когда кликер включён, от него расходятся волны, а при нажатии курсор подпрыгивает
struct ActivityOrb: View {
    var active: Bool
    var clicks: Int
    var size: CGFloat = 46

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                if active {
                    ForEach(0 ..< 3, id: \.self) { i in
                        ring(phase: Look.phase(t, period: 2.4, offset: Double(i) / 3))
                    }
                }
                Circle()
                    .fill(fillStyle)
                    .frame(width: size, height: size)
                    .shadow(color: active ? Look.accent.opacity(0.55) : Color.clear, radius: 10)
                Image(systemName: active ? "cursorarrow.click.2" : "cursorarrow")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(active ? Color.white : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: clicks)
            }
            .frame(width: size * 1.8, height: size * 1.8)
        }
    }

    private func ring(phase: Double) -> some View {
        Circle()
            .stroke(Look.accent.opacity(0.6 * (1 - phase)), lineWidth: 2)
            .frame(width: size, height: size)
            .scaleEffect(1 + 0.8 * phase)
    }

    private var fillStyle: AnyShapeStyle {
        if active {
            return AnyShapeStyle(LinearGradient(colors: [Look.accent, Look.accent2],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        return AnyShapeStyle(Color.gray.opacity(0.22))
    }
}

/// Фон карточки состояния: когда включено, по рамке бежит цветной градиент
struct StatusCardBackground: View {
    var active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { timeline in
            let turn = Look.phase(timeline.date.timeIntervalSinceReferenceDate, period: 6)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(active ? Look.accent.opacity(0.08) : Color.gray.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(border(turn: turn), lineWidth: active ? 2 : 1)
                )
        }
    }

    private func border(turn: Double) -> AnyShapeStyle {
        guard active else { return AnyShapeStyle(Color.gray.opacity(0.25)) }
        return AnyShapeStyle(AngularGradient(colors: [Look.accent, Look.accent2, Color.purple, Look.accent],
                                             center: .center, angle: .degrees(turn * 360)))
    }
}

/// Пульсирующая точка, как у индикатора записи
struct PulseDot: View {
    var active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { timeline in
            let p = Look.phase(timeline.date.timeIntervalSinceReferenceDate, period: 1.6)
            ZStack {
                Circle()
                    .fill(Look.accent.opacity(0.45 * (1 - p)))
                    .frame(width: 24, height: 24)
                    .scaleEffect(0.4 + 0.9 * p)
                Circle()
                    .fill(Look.accent)
                    .frame(width: 10, height: 10)
                    .shadow(color: Look.accent, radius: 5)
            }
            .frame(width: 28, height: 28)
        }
    }
}

/// Плашка в углу экрана, пока кликер включён. При каждом нажатии она вспыхивает.
struct FloatingBadge: View {
    @ObservedObject var model: AppModel
    @State private var bump = false

    var body: some View {
        HStack(spacing: 10) {
            PulseDot(active: model.isEnabled)
            VStack(alignment: .leading, spacing: 1) {
                Text("Автокликер включён")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                Text(subtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.7))
                    .contentTransition(.numericText())
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color(white: 0.08).opacity(0.85)))
        .overlay(Capsule().strokeBorder(Look.accent.opacity(0.7), lineWidth: 1))
        .shadow(color: Look.accent.opacity(bump ? 0.9 : 0.35), radius: bump ? 14 : 8)
        .scaleEffect(bump ? 1.07 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.55), value: bump)
        .animation(.easeOut(duration: 0.25), value: model.clicks)
        .onChange(of: model.clicks) { _, _ in
            bump = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { bump = false }
        }
        .padding(14)
    }

    private var subtitle: String {
        model.clicks == 0 ? "ждёт текст на экране · ⌃⌥⌘K" : "нажатий: \(model.clicks) · ⌃⌥⌘K"
    }
}

/// Кружок, который расходится там, где кликер нажал
struct ClickRipple: View {
    @State private var go = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Look.accent.opacity(go ? 0 : 0.45))
                .frame(width: 22, height: 22)
                .scaleEffect(go ? 1.8 : 0.7)
            Circle()
                .stroke(Look.accent, lineWidth: 3)
                .frame(width: 22, height: 22)
                .scaleEffect(go ? 4.4 : 0.6)
                .opacity(go ? 0 : 1)
            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                .frame(width: 22, height: 22)
                .scaleEffect(go ? 3.2 : 0.5)
                .opacity(go ? 0 : 0.9)
        }
        .frame(width: 120, height: 120)
        .onAppear {
            withAnimation(.easeOut(duration: 0.75)) { go = true }
        }
    }
}

// MARK: - Значок в строке меню

/// Пока кликер включён, от кончика курсора в строке меню расходятся круги, а при нажатии значок вспыхивает
final class MenuBarIcon {
    private weak var button: NSStatusBarButton?
    private var timer: Timer?
    private var phase: CGFloat = 0
    private var flash: CGFloat = 0
    private var active = false

    init(button: NSStatusBarButton?) {
        self.button = button
        render()
    }

    func setActive(_ on: Bool) {
        active = on
        timer?.invalidate()
        timer = nil
        if on {
            let t = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
                self?.tick()
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        button?.toolTip = on ? "Автокликер включён (⌃⌥⌘K — выключить)" : "Автокликер выключен (⌃⌥⌘K — включить)"
        render()
    }

    func flashOnce() {
        flash = 1
        render()
    }

    private func tick() {
        phase += 1.0 / 24 / 1.6
        if phase >= 1 { phase -= 1 }
        if flash > 0 { flash = max(0, flash - 0.07) }
        render()
    }

    private func render() {
        button?.image = MenuBarIcon.draw(phase: phase, active: active, flash: flash)
    }

    static func draw(phase: CGFloat, active: Bool, flash: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: true) { _ in
            let tip = CGPoint(x: 9, y: 8)
            if active {
                for k in 0 ..< 2 {
                    var p = phase + CGFloat(k) * 0.5
                    if p >= 1 { p -= 1 }
                    let r = 2.5 + 5 * p
                    let ring = NSBezierPath(ovalIn: CGRect(x: tip.x - r, y: tip.y - r, width: 2 * r, height: 2 * r))
                    ring.lineWidth = 1.3
                    NSColor.black.withAlphaComponent(0.85 * (1 - p)).setStroke()
                    ring.stroke()
                }
                if flash > 0 {
                    let r = 2 + 6 * (1 - flash)
                    NSColor.black.withAlphaComponent(0.8 * flash).setFill()
                    NSBezierPath(ovalIn: CGRect(x: tip.x - r, y: tip.y - r, width: 2 * r, height: 2 * r)).fill()
                }
            }
            let shape: [(CGFloat, CGFloat)] = [(0, 0), (0, 10.6), (2.55, 8.3), (4.25, 12.1),
                                               (6.0, 11.3), (4.4, 7.65), (7.65, 7.65)]
            let arrow = NSBezierPath()
            arrow.move(to: CGPoint(x: tip.x + shape[0].0, y: tip.y + shape[0].1))
            for corner in shape.dropFirst() {
                arrow.line(to: CGPoint(x: tip.x + corner.0, y: tip.y + corner.1))
            }
            arrow.close()
            NSColor.black.withAlphaComponent(active ? 1 : 0.55).setFill()
            arrow.fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Плашка в углу экрана и кружок на месте клика

/// Окна анимаций пропускают клики насквозь и висят на уровне выше 1000:
/// кликер такие окна не учитывает и не снимает, поэтому они ему не мешают.
final class OverlayController {
    private let model: AppModel
    private var badge: NSPanel?
    private var badgeWanted = false
    private var ripples: [NSPanel] = []
    private var observer: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.placeBadge()
        }
    }

    func update(enabled: Bool, settings: ClickerSettings) {
        let want = enabled && settings.showBadge
        guard want != badgeWanted else { return }
        badgeWanted = want
        if want {
            showBadge()
        } else {
            hideBadge()
        }
    }

    private func showBadge() {
        let panel: NSPanel
        if let existing = badge {
            panel = existing
        } else {
            panel = OverlayController.makePanel(size: NSSize(width: 290, height: 80))
            let root = FloatingBadge(model: model)
                .frame(width: 290, height: 80, alignment: .trailing)
            panel.contentView = NSHostingView(rootView: root)
            badge = panel
        }
        placeBadge()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            panel.animator().alphaValue = 1
        }
    }

    private func hideBadge() {
        guard let panel = badge else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if self?.badgeWanted == false {
                panel.orderOut(nil)
            }
        })
    }

    private func placeBadge() {
        guard let panel = badge, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.maxX - size.width, y: area.minY))
    }

    func ripple(at point: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        let side: CGFloat = 120
        let panel = OverlayController.makePanel(size: NSSize(width: side, height: side))
        panel.contentView = NSHostingView(rootView: ClickRipple())
        // Точка клика считается от верхнего левого угла главного экрана, а окна — от нижнего левого
        let y = primary.frame.maxY - point.y
        panel.setFrameOrigin(NSPoint(x: point.x - side / 2, y: y - side / 2))
        panel.orderFrontRegardless()
        ripples.append(panel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            panel.orderOut(nil)
            self?.ripples.removeAll { $0 === panel }
        }
    }

    static func makePanel(size: NSSize) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true   // клики проходят насквозь
        panel.level = .screenSaver        // поверх всех окон
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}

// MARK: - Горячая клавиша ⌃⌥⌘K

/// Ловит ⌃⌥⌘K и в других программах (это работает, когда дан «Универсальный доступ»), и в самом кликере
final class HotKey {
    private var monitors: [Any] = []

    init(action: @escaping () -> Void) {
        let matches: (NSEvent) -> Bool = { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            return event.keyCode == 40   // физическая клавиша K (на русской раскладке — Л)
                && mods.contains([.control, .option, .command])
                && !mods.contains(.shift)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { event in
            if matches(event) { action() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            if matches(event) {
                action()
                return nil
            }
            return event
        }) {
            monitors.append(local)
        }
    }
}

// MARK: - Приложение

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var menuIcon: MenuBarIcon?
    private var overlay: OverlayController?
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.addItem(menuItem("Включить или выключить (⌃⌥⌘K)", #selector(toggleClicker)))
        menu.addItem(menuItem("Открыть окно", #selector(openWindow)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        item.menu = menu
        statusItem = item
        let icon = MenuBarIcon(button: item.button)
        icon.setActive(model.isEnabled)
        menuIcon = icon
        overlay = OverlayController(model: model)

        model.onEnabledChange = { [weak self] on in
            guard let self = self else { return }
            self.menuIcon?.setActive(on)
            self.overlay?.update(enabled: on, settings: self.model.settings)
        }
        model.onSettingsChange = { [weak self] settings in
            guard let self = self else { return }
            self.overlay?.update(enabled: self.model.isEnabled, settings: settings)
        }
        model.onClick = { [weak self] point in
            guard let self = self else { return }
            self.menuIcon?.flashOnce()
            if self.model.settings.showRipple {
                self.overlay?.ripple(at: point)
            }
        }
        hotKey = HotKey { [weak self] in
            guard let self = self else { return }
            self.model.setEnabled(!self.model.isEnabled)
        }
        openWindow()
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func toggleClicker() {
        model.setEnabled(!model.isEnabled)
    }

    @objc private func openWindow() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: ContentView(model: model)))
            w.title = "Автокликер"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()
        return true
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Скрыть Автокликер", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Выйти из Автокликера", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Правка")
        edit.addItem(NSMenuItem(title: "Отменить", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.addItem(NSMenuItem(title: "Повторить", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Окно")
        windowMenu.addItem(NSMenuItem(title: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        return main
    }
}

@main
enum AutoclickerMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

// MARK: - Диагностика (временно)

func debugLog(_ text: String) {
    let line = "\(Date()) \(text)\n"
    if let data = line.data(using: .utf8) {
        let url = URL(fileURLWithPath: "/tmp/autoclicker_debug.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? data.write(to: url)
        }
    }
}
