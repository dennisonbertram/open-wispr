import SwiftUI

/// Colours from the design file. Night is the dark appearance, First Light the light one.
enum Theme {
    static let page = dynamic(0x071613, 0xFBFAFE)
    static let text = dynamic(0xF4F8F7, 0x0B201D)
    static let secondary = dynamic(0xC3D2CF, 0x38504C)
    static let accent = dynamic(0x5FD4C4, 0x034F46)
    static let button = dynamic(0x0B7A6D, 0x034F46)
    static let muted = dynamic(0x9FB3AF, 0x526864)
    static let selection = dynamic(0x25332F, 0xE6EAEC)
    static let recording = Color(uiColor: color(0xC84B28))

    private static let nightVoices: [UInt32] = [0x5FD4C4, 0xB39CFD, 0x6BBDED, 0xE8A6C8]
    private static let dayVoices: [UInt32] = [0x0B7A6D, 0x7A5BD6, 0x2F8FB5, 0xB0527F]

    static func voices(_ scheme: ColorScheme) -> [[Float]] {
        (scheme == .dark ? nightVoices : dayVoices).map { hex in
            [Float(hex >> 16 & 0xFF) / 255, Float(hex >> 8 & 0xFF) / 255, Float(hex & 0xFF) / 255]
        }
    }

    static func voice(_ person: Int, _ scheme: ColorScheme) -> Color {
        let list = scheme == .dark ? nightVoices : dayVoices
        return Color(uiColor: color(list[person % list.count]))
    }

    private static func dynamic(_ night: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(night) : color(light) })
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1
        )
    }
}
