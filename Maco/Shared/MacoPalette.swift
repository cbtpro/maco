import AppKit
import SwiftUI

/// Quiet Utility semantic colors. Dynamic NSColors also work in AppKit-hosted task windows.
enum MacoPalette {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
    static let canvas = adaptive(0xF3F4F1, 0x171C1C)
    static let surface = adaptive(0xFCFCFA, 0x202727)
    static let ink = adaptive(0x171B19, 0xF0F3EC)
    static let secondary = adaptive(0x62695F, 0xABB4AB)
    static let border = adaptive(0xDDE2D8, 0x3B463F)
    static let soft = adaptive(0xEAEDE6, 0x2C3531)
    static let accent = adaptive(0x285DEB, 0x8DAAFF)
    static let selected = adaptive(0x242925, 0xEAF0E7)
    static let selectedInk = adaptive(0xFCFCFA, 0x171C1C)
    static let success = adaptive(0x237B57, 0x9CDAB9)
    static let warning = adaptive(0x996126, 0xEBC28B)
    static let danger = adaptive(0xA44D71, 0xEEA4BF)
    static let insight = LinearGradient(colors: [Color(red: 0.08, green: 0.14, blue: 0.27),
        Color(red: 0.34, green: 0.58, blue: 0.69), Color(red: 0.87, green: 0.63, blue: 0.43)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}
