import AppKit
import Carbon.HIToolbox
import IOKit.pwr_mgt

/// 아이폰에서 온 명령을 맥의 마우스 · 키보드 · 소리로 바꾼다. main thread 에서만 쓴다.
/// `dry` 면 실제로 움직이지 않고, 무엇을 했을지만 한 줄씩 적는다(시험용).
final class Input {
    private let dry: Bool
    private let source = CGEventSource(stateID: .hidSystemState)
    private var pointer = (at: CGPoint.zero, time: -1.0)
    private var lastClick = (at: CGPoint.zero, time: -1.0, count: 0)
    private var scrollRest = CGPoint.zero
    private var awake = (id: IOPMAssertionID(0), time: -100.0)
    private var dryLevel: Float = 0.5, dryMuted = false

    init(dry: Bool) { self.dry = dry }

    // MARK: 권한

    /// 다른 앱에 마우스 · 키보드 신호를 보내도 되는지. 음량과 바로가기는 이 권한이 없어도 된다.
    var allowed: Bool { dry || CGPreflightPostEventAccess() || AXIsProcessTrusted() }
    func askPermission() { if !dry { CGRequestPostEventAccess() } }

    // MARK: 포인터

    func move(_ dx: Double, _ dy: Double) {
        let from = location
        go(to: inside(CGPoint(x: from.x + dx, y: from.y + dy), from: from), dx, dy)
    }

    func click() {
        let at = location, near = hypot(at.x - lastClick.at.x, at.y - lastClick.at.y) < 6
        let again = near && now - lastClick.time < NSEvent.doubleClickInterval
        lastClick = (at, now, again ? lastClick.count + 1 : 1)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(lastClick.count))
            post(event, type == .leftMouseUp ? "click \(lastClick.count)" : nil)
        }
    }

    func scroll(_ dx: Double, _ dy: Double) {
        // 픽셀은 정수로만 보낼 수 있다. 버린 나머지를 모아야 천천히 밀 때도 움직인다
        let x = dx + scrollRest.x, y = dy + scrollRest.y
        scrollRest = CGPoint(x: x - x.rounded(), y: y - y.rounded())
        guard x.rounded() != 0 || y.rounded() != 0 else { return }
        post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                     wheel1: Int32(y.rounded()), wheel2: Int32(x.rounded()), wheel3: 0),
             "scroll \(Int(x.rounded())) \(Int(y.rounded()))")
    }

    /// 포인터를 다음 화면의 한가운데로 옮긴다.
    func nextScreen() {
        let all = screens, here = all.firstIndex { $0.contains(location) } ?? 0
        guard all.count > 1 else { return }
        let next = all[(here + 1) % all.count]
        go(to: CGPoint(x: next.midX, y: next.midY), 0, 0)
    }

    var screens: [CGRect] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.map(CGDisplayBounds)
    }

    // MARK: 키보드

    private static let keys: [String: (code: Int, flags: CGEventFlags)] = [
        "left": (kVK_LeftArrow, []), "right": (kVK_RightArrow, []),
        "up": (kVK_UpArrow, []), "down": (kVK_DownArrow, []),
        "enter": (kVK_Return, []), "esc": (kVK_Escape, []), "space": (kVK_Space, []),
        "tab": (kVK_Tab, []), "delete": (kVK_Delete, []),
        "full": (kVK_ANSI_F, []), "mute": (kVK_ANSI_M, []), // 유튜브 · 넷플릭스 등의 전체 화면 · 음소거
        "back": (kVK_ANSI_LeftBracket, .maskCommand),       // 브라우저의 이전 페이지
        "bigger": (kVK_ANSI_Equal, .maskCommand), "smaller": (kVK_ANSI_Minus, .maskCommand),
    ]

    func key(_ name: String) {
        guard let key = Self.keys[name] else { return }
        // 한글 입력 상태에서는 F 가 ㄹ 로 들어가 단축키가 듣지 않는다
        afterLatin(["full", "mute"].contains(name)) { self.press(key.code, key.flags, name) }
    }

    func type(_ text: String, enter: Bool) {
        let text = String(String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .control })).prefix(500))
        guard !text.isEmpty || enter else { return }
        afterLatin(!text.isEmpty) {
            for character in text {
                let units = Array(character.utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: self.source, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    self.post(event, nil)
                }
            }
            if self.dry { print("type \(text)") }
            if enter { self.press(kVK_Return, [], "enter") }
        }
    }

    /// 키보드의 재생 · 멈춤 키. 앞에 있는 창과 상관없이 지금 재생 중인 영상에 듣는다.
    func playPause() {
        for (state, flags) in [(0xa, 0xa00), (0xb, 0xb00)] {
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(flags)), timestamp: 0,
                windowNumber: 0, context: nil, subtype: 8, data1: Int(NX_KEYTYPE_PLAY) << 16 | state << 8, data2: -1)
            post(event?.cgEvent, state == 0xb ? "play" : nil)
        }
    }

    // MARK: 소리

    var level: Float? { dry ? dryLevel : Sound.level }
    var muted: Bool { dry ? dryMuted : Sound.muted }

    func volume(_ step: Int) {
        guard let level else { return key(step > 0 ? "up" : "down") }   // 맥이 조절하지 못하는 출력
        let next = min(max(level + Float(step) / 20, 0), 1)
        if dry { dryLevel = next; dryMuted = false; print("volume \(Int((next * 100).rounded()))") } else {
            Sound.set(next)
            if step > 0 { Sound.muted = false }
        }
    }

    func toggleMute() {
        if dry { dryMuted.toggle(); print("mute \(dryMuted)") } else if Sound.canMute { Sound.muted.toggle() } else { key("mute") }
    }

    // MARK: 그 밖

    func open(_ link: Link) {
        guard let url = URL(string: link.url), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        if dry { print("open \(link.url)") } else { NSWorkspace.shared.open(url) }
    }

    /// 꺼진 화면을 켜고, 쓰는 동안 화면 보호기가 뜨지 않게 한다.
    func wake() {
        guard !dry, now - awake.time > 5 else { return }
        awake.time = now
        IOPMAssertionDeclareUserActivity("맥 리모컨" as CFString, kIOPMUserActiveLocal, &awake.id)
    }

    // MARK: -

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// 이어서 미는 동안에는 내가 옮긴 자리를 쓴다. 시스템이 알려 주는 자리는 한 박자 늦을 수 있다.
    /// 시험할 때도 내가 옮긴 자리만 쓴다. 진짜 마우스가 움직이면 결과가 달라진다.
    private var location: CGPoint {
        dry || now - pointer.time < 0.15 ? pointer.at : CGEvent(source: nil)?.location ?? .zero
    }

    private func go(to point: CGPoint, _ dx: Double, _ dy: Double) {
        pointer = (point, now)
        let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        post(event, "move \(dx) \(dy) -> \(Int(point.x)) \(Int(point.y))")
    }

    private func inside(_ point: CGPoint, from old: CGPoint) -> CGPoint {
        let all = screens
        if all.contains(where: { $0.contains(point) }) { return point }
        guard let screen = all.first(where: { $0.contains(old) }) ?? all.first else { return old }
        return CGPoint(x: min(max(point.x, screen.minX), screen.maxX - 1), y: min(max(point.y, screen.minY), screen.maxY - 1))
    }

    private func press(_ code: Int, _ flags: CGEventFlags, _ name: String) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
            event?.flags = flags
            post(event, down ? nil : "key \(name)")
        }
    }

    /// 한글 입력기가 켜져 있으면 영문으로 바꾸고, 바뀔 틈을 준 뒤에 실행한다.
    private func afterLatin(_ needed: Bool, _ work: @escaping () -> Void) {
        guard needed, !dry, let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(current, kTISPropertyInputSourceIsASCIICapable),
              !CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue()),
              let latin = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue(),
              TISSelectInputSource(latin) == noErr
        else { return work() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func post(_ event: CGEvent?, _ note: String?) {
        if dry { if let note { print(note) } } else { event?.post(tap: .cghidEventTap) }
    }
}
