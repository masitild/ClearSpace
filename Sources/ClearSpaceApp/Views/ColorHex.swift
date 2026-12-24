import ClearSpaceCore
import SwiftUI

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((value >> 16) & 0xFF) / 255.0
            g = Double((value >> 8) & 0xFF) / 255.0
            b = Double(value & 0xFF) / 255.0
        } else {
            r = 0.5
            g = 0.5
            b = 0.5
        }
        self.init(red: r, green: g, blue: b)
    }
}

extension FileCategory {
    var color: Color { Color(hex: hexColor) }
}

extension JunkCategory {
    var color: Color { Color(hex: hexColor) }
}
