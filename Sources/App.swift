import AppKit
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI
import SystemConfiguration

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings: Settings
    private let input: Input
    private let server: Server
    private let dry: Bool
    private let model = Model()
    private var item: NSStatusItem?
    private var window: NSWindow?
    private var lastState = ""
    private var awake: NSObjectProtocol?, activity: NSObjectProtocol?

    init(settings: Settings, web: URL, dry: Bool) {
        self.settings = settings
        self.dry = dry
        input = Input(dry: dry)
        server = Server(settings: settings, web: web)
    }

    func applicationDidFinishLaunching(_: Notification) {
        // 창이 없는 앱은 맥이 느리게 돌린다(App Nap). 아이폰이 언제 붙어도 바로 대답하도록 막는다
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "아이폰을 기다리는 중")
        server.greeting = { [unowned self] in state() }
        server.onMessage = { [unowned self] in handle($0) }
        server.onPhones = { [unowned self] in phones($0) }
        server.start { [unowned self] problem in
            if dry { print(problem ?? "ready \(settings.file.port)") }
            model.problem = problem
            if problem != nil { showWindow() }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
            server.sweep()
            let allowed = input.allowed
            if model.allowed != allowed { model.allowed = allowed }
            tell()
        }
        guard !dry else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "av.remote", accessibilityDescription: "맥 리모컨")
        item.menu = NSMenu()
        item.menu?.delegate = self
        self.item = item
        model.allowed = input.allowed
        showWindow()
        if !model.allowed { input.askPermission() }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: 아이폰과 주고받기

    private func handle(_ message: [String: Any]) {
        func number(_ name: String) -> Double {
            let value = (message[name] as? NSNumber)?.doubleValue ?? 0
            return value.isFinite ? min(max(value, -3_000), 3_000) : 0
        }
        input.wake()
        switch message["t"] as? String {
        case "move": input.move(number("x"), number("y"))
        case "scroll": input.scroll(number("x"), number("y"))
        case "click": input.click()
        case "play": input.playPause()
        case "key": input.key(message["k"] as? String ?? "")
        case "type": input.type(message["s"] as? String ?? "", enter: message["enter"] as? Bool ?? false)
        case "volume": input.volume(number("d") > 0 ? 1 : -1); tell()
        case "mute": input.toggleMute(); tell()
        case "screen": input.nextScreen()
        case "open":
            let index = Int(number("i"))
            if settings.file.links.indices.contains(index) { input.open(settings.file.links[index]) }
        default: break
        }
    }

    /// 아이폰 화면에 보여 줄 맥의 상태.
    private func state() -> String {
        var state: [String: Any] = [
            "t": "state", "allowed": input.allowed, "muted": input.muted, "screens": input.screens.count,
            "mac": SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "맥",
            "app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
            "links": settings.file.links.map(\.name),
        ]
        if let level = input.level { state["volume"] = Int((level * 100).rounded()) }
        let data = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// 상태가 바뀌었을 때만 알린다.
    private func tell() {
        guard model.phones > 0 else { return }
        settings.refresh()
        let state = state()
        if state != lastState {
            lastState = state
            server.broadcast(state)
        }
    }

    private func phones(_ count: Int) {
        if dry { print("phones \(count)") }
        model.phones = count
        // 아이폰이 붙어 있는 동안에는 맥이 잠들지 않게 한다
        if count > 0, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "아이폰 리모컨 연결")
        } else if count == 0, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    // MARK: 메뉴 막대

    func menuNeedsUpdate(_ menu: NSMenu) {
        settings.refresh()
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        add(model.phones > 0 ? "아이폰 \(model.phones)대 연결됨" : "연결된 아이폰 없음", nil)
        if let problem = model.problem ?? settings.problem { add(problem, nil) }
        menu.addItem(.separator())
        add("아이폰 연결하기…", #selector(showWindow))
        add("바로가기 고치기…", #selector(editLinks))
        add("로그인할 때 자동으로 켜기", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        add("열쇠 새로 만들기…", #selector(renewKey))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "맥 리모컨 종료", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    @objc private func showWindow() {
        settings.refresh()
        let name = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" } ?? "localhost"
        model.show("http://\(name):\(settings.file.port)/?k=\(settings.file.key)")
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: ConnectView(model: model) { [unowned self] in
                input.askPermission()
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }))
            window.title = "맥 리모컨"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func editLinks() {
        NSWorkspace.shared.open([settings.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func renewKey() {
        let alert = NSAlert()
        alert.messageText = "열쇠를 새로 만들까요?"
        alert.informativeText = "지금 연결한 아이폰은 모두 끊깁니다. 새 QR 코드로 다시 연결해야 합니다."
        alert.addButton(withTitle: "새로 만들기")
        alert.addButton(withTitle: "취소")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try settings.renewKey()
            server.dropAll()
            showWindow()
        } catch { NSAlert(error: error).runModal() }
    }
}

final class Model: ObservableObject {
    @Published var allowed = true
    @Published var phones = 0
    @Published var problem: String?
    @Published private(set) var address = ""
    @Published private(set) var code = NSImage()

    func show(_ address: String) {
        guard address != self.address else { return }
        self.address = address
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(address.utf8)
        filter.correctionLevel = "M"
        // 한 칸이 한 점인 그림이다. 크게 만들어 두어야 가장자리가 흐려지지 않는다
        guard let image = filter.outputImage?.samplingNearest().transformed(by: .init(scaleX: 16, y: 16)) else { return }
        let rep = NSCIImageRep(ciImage: image)
        code = NSImage(size: rep.size)
        code.addRepresentation(rep)
    }
}

struct ConnectView: View {
    @ObservedObject var model: Model
    let allow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            Image(nsImage: model.code)
                .resizable()
                .frame(width: 216, height: 216)
                .padding(14)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("아이폰으로 비출 QR 코드")
            VStack(alignment: .leading, spacing: 12) {
                Text("아이폰을 리모컨으로").font(.title2.bold())
                step(1, "아이폰을 맥북과 같은 Wi-Fi에 연결합니다.")
                step(2, "아이폰 카메라로 QR 코드를 비추고, 나타난 주소를 누릅니다.")
                step(3, "Safari에서 ⋯ › 공유 › ‘홈 화면에 추가’를 누르면 다음부터 앱처럼 열립니다.")
                Divider().padding(.vertical, 2)
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                if model.allowed {
                    Label("맥을 움직일 권한이 있습니다.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Label("손쉬운 사용에서 ‘맥 리모컨’을 켜야 포인터와 키가 움직입니다.", systemImage: "hand.raised.fill")
                        .foregroundStyle(.orange)
                    Button("설정 열기", action: allow)
                }
                Label(model.phones > 0 ? "아이폰 \(model.phones)대가 연결되어 있습니다." : "아직 연결된 아이폰이 없습니다.",
                      systemImage: model.phones > 0 ? "iphone.radiowaves.left.and.right" : "iphone")
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
        .frame(width: 640)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").font(.headline.monospacedDigit()).foregroundStyle(.orange)
            Text(text)
        }
    }
}
