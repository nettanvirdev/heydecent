import SwiftUI

/// Background for a text field that sits inside a `SettingsGroup` (where `Theme.field` would
/// match the group and disappear): a recessed, slightly darker well with a faint rim.
struct InsetFieldBackground: View {
    var cornerRadius: CGFloat = 8
    var focused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color(hex: 0x1C1C1E))
            .overlay(shape.strokeBorder(focused ? Theme.cursorBlue.opacity(0.7) : Color.white.opacity(0.09), lineWidth: 1))
    }
}
