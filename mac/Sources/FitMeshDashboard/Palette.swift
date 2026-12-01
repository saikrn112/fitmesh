import AppKit
import SwiftUI

/// Reference data-viz palette (validated categorical order; separate light and dark steps).
enum Palette {
    static let series1 = Color(light: 0x2a78d6, dark: 0x3987e5) // blue
    static let series2 = Color(light: 0xeb6834, dark: 0xd95926) // orange
    static let series3 = Color(light: 0x1baf7a, dark: 0x199e70) // aqua
    static let series4 = Color(light: 0xeda100, dark: 0xc98500) // yellow
    static let unspecified = Color(light: 0xa9a8a0, dark: 0x6b6a64)
    // Sleep stages follow the familiar Apple Health convention (deep indigo → core blue → REM cyan →
    // awake coral). Validated: adjacent CVD ΔE ≥ 12 in both modes. Lightness varies on purpose
    // (stages are ordered); lowest-contrast steps are relieved by legend, totals, hover and table.
    static let sleepDeep = Color(light: 0x3a2fa8, dark: 0x4f47d6)
    static let sleepLight = Color(light: 0x0a6fe0, dark: 0x1a8cff)
    static let sleepREM = Color(light: 0x1fa8dc, dark: 0x4fd1ff)
    static let sleepAwake = Color(light: 0xe8553a, dark: 0xff6f57)
    // Status colors: reserved, always paired with an icon + label.
    static let good = Color(light: 0x0ca30c, dark: 0x0ca30c)
    static let warning = Color(light: 0xfab219, dark: 0xfab219)
    static let critical = Color(light: 0xd03b3b, dark: 0xd03b3b)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                           green: CGFloat((hex >> 8) & 0xff) / 255,
                           blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }
}
