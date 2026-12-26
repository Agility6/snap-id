import SwiftUI
import SnapIDCore

struct BrowserWindow: View {
    let browser: Browser
    @Environment(\.displayScale) private var scale
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let pixels = max(proxy.size.width, proxy.size.height) * scale
                ZStack {
                    Color(white: 0.055)
                    PhotoCanvasView(browser: browser)
                    if let message = browser.message {
                        placeholder(message, icon: "photo.badge.exclamationmark")
                    } else if browser.scanning || (browser.session?.cursor != nil && browser.frame == nil) {
                        ProgressView().controlSize(.small).padding(12)
                            .background(.regularMaterial, in: Circle())
                    } else if let folder = browser.session?.folder, browser.session?.cursor == nil, !browser.subfolders.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("选择相册").font(.title2.weight(.semibold))
                            Text(folder.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            ScrollView {
                                LazyVStack(spacing: 6) {
                                    ForEach(browser.subfolders, id: \.self) { url in
                                        Button {
                                            browser.open(url, parent: folder)
                                        } label: {
                                            HStack {
                                                Image(systemName: "folder.fill").foregroundStyle(.blue)
                                                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                                Spacer()
                                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                            }.padding(12).contentShape(Rectangle())
                                        }.buttonStyle(.plain).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            }
                        }.padding(.vertical, 32).frame(maxWidth: 460, maxHeight: 520)
                    } else if browser.session == nil {
                        placeholder("选择包含 Nikon NEF 原片的文件夹", icon: "photo.stack")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
                .onChange(of: pixels, initial: true) { _, value in browser.resize(longEdge: value) }
            }
            if let session = browser.session, let cursor = session.cursor {
                VStack(spacing: 0) {
                    if let photo = browser.frame?.photo {
                        RatingBar(browser: browser, cull: session.culls[photo.id] ?? Cull(), autoAdvance: session.autoAdvance)
                    }
                    info(session, cursor)
                    if browser.showsFilmstrip {
                        FilmstripView(photos: session.photos, culls: session.culls, selected: cursor) { index in
                            browser.navigate(.select(index))
                            focused = true
                        }
                        .id(session.folder)
                    }
                }
                .background(.ultraThinMaterial)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { event in
            browser.navigate(event.key == .rightArrow ? .next : .previous)
            return .handled
        }
        .onKeyPress(phases: [.down, .repeat]) { event in
            guard browser.session?.cursor != nil,
                  event.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
            let action: SnapIDCore.Action
            switch event.key {
            case .tab where !event.modifiers.contains(.shift): action = .toggleAutoAdvance
            default:
                switch event.characters.lowercased() {
                case "p": action = .setFlag(.pick)
                case "x": action = .setFlag(.reject)
                case "u": action = .setFlag(.none)
                default:
                    guard let value = Int(event.characters), let rating = Rating(rawValue: value) else { return .ignored }
                    action = .setRating(rating)
                }
            }
            if event.phase == .down { browser.navigate(action) }
            return .handled
        }
        .onKeyPress(.space, phases: [.down, .repeat, .up]) { event in
            guard browser.frame != nil else { return .ignored }
            if event.phase == .up {
                browser.canvas?.endFocus()
            } else if event.phase == .down && event.modifiers.isEmpty {
                browser.canvas?.beginFocus()
            }
            return .handled
        }
        .navigationTitle(browser.frame?.photo.id.rawURL.lastPathComponent ?? "SnapID")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if let parent = browser.parentFolder {
                    Button { browser.open(parent) } label: { Label("返回相册列表", systemImage: "chevron.backward") }
                }
                Button(action: browser.chooseFolder) { Label("打开文件夹", systemImage: "folder") }
                    .help("打开文件夹 (⌘O)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { browser.navigate(.previous) } label: { Label("上一张", systemImage: "chevron.left") }
                    .disabled((browser.session?.cursor ?? 0) == 0)
                Button { browser.navigate(.next) } label: { Label("下一张", systemImage: "chevron.right") }
                    .disabled((browser.session?.cursor ?? 0) + 1 >= (browser.session?.photos.count ?? 0))
            }
            ToolbarItem(placement: .primaryAction) {
                Button { browser.showsFilmstrip.toggle() } label: {
                    Label(browser.showsFilmstrip ? "隐藏缩略图" : "显示缩略图", systemImage: "rectangle.bottomthird.inset.filled")
                }
                .help(browser.showsFilmstrip ? "隐藏缩略图 (⌘T)" : "显示缩略图 (⌘T)")
                .keyboardShortcut("t", modifiers: .command)
                .disabled(browser.session?.cursor == nil)
            }
        }
        .onAppear {
            focused = true
            if browser.session == nil, let path = ProcessInfo.processInfo.environment["SNAPID_FOLDER"] {
                browser.open(URL(fileURLWithPath: path, isDirectory: true))
            }
        }
        .onChange(of: browser.scanning) { _, scanning in if !scanning { focused = true } }
    }

    private func placeholder(_ text: String, icon: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 48, weight: .light)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("打开文件夹…", action: browser.chooseFolder)
                .controlSize(.large).buttonStyle(.borderedProminent)
        }.padding(32)
    }

    private func confirmReload() {
        let alert = NSAlert()
        alert.messageText = "放弃未保存的修改并重新载入相册？"
        alert.informativeText = "将以磁盘上的 XMP 为准。已保存的修改不受影响。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "放弃并重新载入").hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn { browser.discardAndReload() }
    }

    private func info(_ session: Session, _ index: Int) -> some View {
        HStack(spacing: 10) {
            if let error = browser.saves.errors.first {
                Label("\(browser.saves.errors.count) 张未保存", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).help("\(error.key.rawURL.lastPathComponent)：\(error.value)")
                Button("重试") { browser.saves.retry() }.focusable(false)
                Button("重新载入…") { confirmReload() }.disabled(browser.saves.saving).focusable(false)
            } else if browser.frame?.photo.sidecarState == .blocked {
                Label("XMP 异常 · 此照片只读", systemImage: "lock.fill").foregroundStyle(.orange)
                    .help("XMP 无法安全修改，请检查格式、评分和同名文件。")
            } else {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(session.folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                if browser.issueCount > 0 {
                    Label("\(browser.issueCount) 项读取异常", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if browser.saves.saving { Text("正在保存…").foregroundStyle(.secondary) }
            }
            Spacer()
            if browser.frame != nil {
                Text("按住空格查焦").foregroundStyle(.secondary)
                Button("适应窗口") { browser.canvas?.resetZoom() }
                    .keyboardShortcut("0", modifiers: .command)
                    .help("还原缩放 (⌘0)")
                    .focusable(false)
            }
            Text("\(index + 1) / \(session.photos.count)").monospacedDigit()
        }
        .font(.callout).padding(.horizontal, 18).frame(height: 36)
    }
}
