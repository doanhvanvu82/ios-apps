import SwiftUI

/// Màu theo ngữ nghĩa cho nền sáng/tối. Cặp chữ/nền giữ tương phản ≥ 4.5:1.
enum Theme {
    static let background = dynamic(0xF7F5F0, 0x111820)
    static let card = dynamic(0xFFFFFF, 0x1B2530)
    static let key = dynamic(0xF0EDE5, 0x2A3643)
    static let text = dynamic(0x1C2521, 0xF3F5F4)
    static let muted = dynamic(0x59645E, 0xAAB5B0)
    static let border = dynamic(0xE5E2D9, 0x35413D)
    static let brand = dynamic(0x176B50, 0x55C99A)
    /// Nền của nút có chữ trắng.
    static let action = dynamic(0x176B50, 0x1F7A5C)
    static let expense = dynamic(0xB5473C, 0xF07A6D)
    /// Phần gộp "Còn lại" trong biểu đồ; khác màu xám của danh mục "Khác".
    static let rest = dynamic(0xC3CAC5, 0x56635E)
    static let highlight = dynamic(0xE6F2EC, 0x1D3B34)
    static let hero = LinearGradient(
        colors: [dynamic(0x176B50, 0x246B53), dynamic(0x104C3B, 0x184A3B)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Màu danh mục; `Category.color` là vị trí trong mảng này.
    static let palette = [
        dynamic(0xB84B3E, 0xFF8272), dynamic(0x3569B8, 0x78A8FF), dynamic(0xA66A00, 0xF4B84A),
        dynamic(0x6A56A5, 0xB6A0FF), dynamic(0x287D82, 0x68C8CD), dynamic(0x8B5B20, 0xD99A52),
        dynamic(0x3478A5, 0x72B9E8), dynamic(0x7053A8, 0xB7A0F2), dynamic(0xB14972, 0xF184AC),
        dynamic(0xA43F4A, 0xF27E88), dynamic(0x36744C, 0x79C78E), dynamic(0x66736B, 0xAAB5B0),
    ]

    private static func dynamic(_ light: Int, _ dark: Int) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Category {
    /// File khôi phục có thể mang số màu ngoài bảng.
    var tint: Color { Theme.palette.indices.contains(color) ? Theme.palette[color] : Theme.palette[11] }
}

extension Font {
    static func money(_ style: Font.TextStyle) -> Font {
        .system(style, design: .rounded).weight(.bold).monospacedDigit()
    }
}

extension Date {
    var month: DateInterval { Calendar.current.dateInterval(of: .month, for: self)! }

    func addingMonths(_ n: Int) -> Date { Calendar.current.date(byAdding: .month, value: n, to: self) ?? self }
}

extension View {
    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: 24))
            .shadow(color: .black.opacity(0.05), radius: 12, y: 3)
    }

    /// Ô nhập / nút chọn.
    func field() -> some View {
        padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Theme.card, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border, lineWidth: 1))
    }

    func screen() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.background)
            .foregroundStyle(Theme.text)
    }
}

struct IconTile: View {
    let symbol: String
    var tint = Theme.brand
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.15), in: .rect(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

/// Chọn tháng, đặt giữa thanh tiêu đề của Trang chủ và Báo cáo.
struct MonthBar: View {
    @Binding var month: Date

    var body: some View {
        HStack(spacing: 0) {
            step(-1, "chevron.left", "Tháng trước")
            Button { month = Date() } label: {
                Text("Tháng \(month.formatted(.dateTime.month(.defaultDigits))), \(month.formatted(.dateTime.year()))")
                    .font(.headline)
                    .lineLimit(1)
                    .frame(minWidth: 128, minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityHint("Về tháng này")
            step(1, "chevron.right", "Tháng sau")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
    }

    private func step(_ value: Int, _ symbol: String, _ label: String) -> some View {
        Button { month = month.addingMonths(value) } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.brand)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
    }
}

/// Lưới chọn biểu tượng, dùng cho danh mục và tài khoản.
struct SymbolPicker: View {
    let symbols: [String]
    @Binding var selection: String
    var tint = Theme.brand

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
            ForEach(Array(symbols.enumerated()), id: \.element) { i, symbol in
                Button { selection = symbol } label: {
                    IconTile(symbol: symbol, tint: symbol == selection ? tint : Theme.muted, size: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .strokeBorder(symbol == selection ? tint : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Biểu tượng \(i + 1)")
                .accessibilityAddTraits(symbol == selection ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
    }
}
