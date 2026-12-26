import SwiftUI
import SnapIDCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let browser = Browser()

    private var draining = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !draining else { return .terminateCancel }
        guard browser.saves.saving || !browser.saves.errors.isEmpty else { return .terminateNow }
        // .terminateLater may run a nested modal loop that blocks the main-actor save queue.
        // Return to the normal event loop and request termination again after draining.
        draining = true
        Task {
            while !(await browser.finishSaving()) {
                let alert = NSAlert()
                alert.messageText = "还有 \(browser.saves.errors.count) 张照片未保存"
                alert.informativeText = browser.saves.errors.values.first ?? "请检查 XMP 文件。"
                alert.addButton(withTitle: "取消退出")
                alert.addButton(withTitle: "重试")
                alert.addButton(withTitle: "放弃未保存的修改并退出").hasDestructiveAction = true
                switch alert.runModal() {
                case .alertSecondButtonReturn:
                    browser.saves.retry()
                case .alertThirdButtonReturn:
                    browser.saves.discardFailures()
                default:
                    draining = false
                    return
                }
            }
            draining = false
            sender.terminate(nil)
        }
        return .terminateCancel
    }
}

@main
struct SnapIDApp: App {
    init() { SnapIDEngine.checkABI() }

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var browser: Browser { delegate.browser }

    var body: some Scene {
        Window("SnapID", id: "browser") {
            BrowserWindow(browser: browser)
                .frame(minWidth: 680, minHeight: 440)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文件夹…") { browser.chooseFolder() }.keyboardShortcut("o")
            }
        }
    }
}
