import AppKit

// 시험할 때만 쓰는 인자: --dry-run(실제로 움직이지 않음) --settings <파일> --web <폴더>
func argument(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[index + 1]
}

let dry = CommandLine.arguments.contains("--dry-run")
if dry { setlinebuf(stdout) }
let application = NSApplication.shared
application.setActivationPolicy(dry ? .prohibited : .accessory)

let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacRemote")
let file = argument("--settings").map(URL.init(fileURLWithPath:)) ?? folder.appendingPathComponent("settings.json")
let web = argument("--web").map(URL.init(fileURLWithPath:)) ?? Bundle.main.resourceURL!.appendingPathComponent("web")

do {
    let delegate = App(settings: try Settings(url: file), web: web, dry: dry)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
} catch {
    let alert = NSAlert(error: error)
    alert.messageText = "설정 파일을 읽지 못해 켜지 못했습니다."
    alert.informativeText = "\(file.path)\n\n\(error.localizedDescription)\n\n파일을 고치거나 지운 뒤 다시 켜 주세요."
    if dry { print(error) } else { alert.runModal() }
    exit(1)
}
