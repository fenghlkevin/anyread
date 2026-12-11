import SwiftUI

enum ReaderTheme: String, CaseIterable, Identifiable {
    case paper, sand, sage, fog, charcoal, night

    var id: Self { self }

    var name: String {
        switch self {
        case .paper: "柔白"
        case .sand: "暖砂"
        case .sage: "鼠尾草"
        case .fog: "雾灰"
        case .charcoal: "深灰"
        case .night: "深夜"
        }
    }

    var colorScheme: ColorScheme {
        switch self {
        case .charcoal, .night: .dark
        default: .light
        }
    }

    private var palette: (paper: UInt32, ink: UInt32, accent: UInt32, panel: UInt32, highlight: UInt32) {
        switch self {
        case .paper: (0xf7f5f0, 0x302d27, 0x775039, 0xeeebe3, 0xf0c76a)
        case .sand: (0xf5eedf, 0x392e24, 0x795135, 0xece1cb, 0xe9bf6c)
        case .sage: (0xe8eee3, 0x26392e, 0x38634d, 0xdce7d8, 0xe8ce77)
        case .fog: (0xdfe5e8, 0x26323b, 0x355c73, 0xd0dbe1, 0xf0ce7e)
        case .charcoal: (0x343638, 0xd0cdc7, 0xd5b89d, 0x414345, 0xd3b88b)
        case .night: (0x222827, 0xe9e4d8, 0xe2bd84, 0x303836, 0xe9c575)
        }
    }

    var paper: Color { color(palette.paper) }
    var panel: Color { color(palette.panel) }
    var ink: Color { color(palette.ink) }
    var accent: Color { color(palette.accent) }

    var webColors: [String: String] {
        ["paper": hex(palette.paper), "ink": hex(palette.ink),
         "accent": hex(palette.accent), "highlight": hex(palette.highlight)]
    }

    private func color(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }

    private func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
}

enum ReaderFont: String, CaseIterable, Identifiable {
    case standard, sans, serif, kai, rounded, square, local
    var id: Self { self }

    var name: String {
        switch self {
        case .standard: "图书默认"
        case .sans: "黑体"
        case .serif: "宋体"
        case .kai: "楷体"
        case .rounded: "圆体"
        case .square: "方体"
        case .local: "本机字体"
        }
    }

    func css(localName: String) -> String {
        switch self {
        case .standard: return "Georgia, 'Songti SC', serif"
        case .sans: return "'PingFang SC', 'Helvetica Neue', sans-serif"
        case .serif: return "'Songti SC', Georgia, serif"
        case .kai: return "'Kaiti SC', 'STKaiti', serif"
        case .rounded: return "'Yuanti SC', 'Hiragino Maru Gothic ProN', sans-serif"
        case .square: return "'STFangsong', 'FangSong', 'Songti SC', serif"
        case .local:
            if localName.isEmpty { return ReaderFont.standard.css(localName: "") }
            let name = localName.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(name)\", 'Songti SC', serif"
        }
    }
}

enum ReaderMode: String, CaseIterable, Identifiable {
    case scroll, paged
    var id: Self { self }
    var name: String { self == .scroll ? "滚动" : "翻页" }
}

enum ReaderSpread: String, CaseIterable, Identifiable {
    case auto, single, double
    var id: Self { self }
    var name: String {
        switch self {
        case .auto: "自适应"
        case .single: "单页"
        case .double: "双页"
        }
    }
}

enum ReaderSelectionMenu: String, CaseIterable, Identifiable {
    case automatic, secondaryClick, disabled
    var id: Self { self }
    var name: String {
        switch self {
        case .automatic: "自动弹出"
        case .secondaryClick: "右键弹出"
        case .disabled: "关闭"
        }
    }
}
