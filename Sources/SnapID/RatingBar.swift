import SwiftUI
import SnapIDCore

struct RatingBar: View {
    let browser: Browser
    let cull: Cull
    let autoAdvance: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                Button { browser.navigate(.setRating(.none)) } label: {
                    Image(systemName: "star.slash").frame(width: 26, height: 28)
                }.help("清除星级 (0)").accessibilityLabel("清除星级")
                ForEach(1...5, id: \.self) { number in
                    Button { if let rating = Rating(rawValue: number) { browser.navigate(.setRating(rating)) } } label: {
                        let filled = number <= cull.rating.rawValue
                        Image(systemName: filled ? "star.fill" : "star")
                            .foregroundStyle(filled ? Color.yellow : Color.secondary)
                            .frame(width: 25, height: 28).contentShape(Rectangle())
                    }
                    .help("\(number) 星 (\(number))").accessibilityLabel("\(number) 星")
                }
            }.disabled(!browser.canEdit)
            Divider().frame(height: 16)
            HStack(spacing: 4) {
                flag(.pick, "保留", "flag.fill", "P", .green)
                flag(.reject, "剔除", "xmark", "X", .red)
                flag(.none, "清除旗标", "flag.slash", "U", .secondary)
            }.disabled(!browser.canEdit)
            Spacer(minLength: 4)
            Button { browser.navigate(.toggleAutoAdvance) } label: {
                Label("自动前进", systemImage: autoAdvance ? "checkmark.square.fill" : "square")
                    .foregroundStyle(autoAdvance ? Color.accentColor : Color.secondary)
            }
            .help("评分或标记后前进到下一张 (Tab)")
            .accessibilityValue(autoAdvance ? "已开启" : "已关闭")
        }
        .buttonStyle(.plain).focusable(false)
        .onChange(of: cull) { _, value in browser.ratingUpdated(value) }
        .padding(.horizontal, 18).frame(height: 36)
    }

    private func flag(_ flag: Flag, _ title: String, _ symbol: String, _ key: String, _ color: Color) -> some View {
        let selected = cull.flag == flag && flag != .none
        return Button { browser.navigate(.setFlag(flag)) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(key).font(.caption.monospaced())
            }
            .foregroundStyle(selected ? color : Color.secondary)
            .padding(.horizontal, 8).frame(height: 26)
            .background(selected ? color.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .help("\(title) (\(key))").accessibilityLabel(title)
        .accessibilityValue(selected ? "已标记" : "")
    }
}
