import SwiftUI

/// Background for a text field that sits inside a `SettingsGroup` (where `Theme.field` would
/// match the group and disappear): a recessed, slightly darker well with a faint rim.
struct InsetFieldBackground: View {
    var cornerRadius: CGFloat = 8
    var focused = false
    @Environment(\.accent) private var accent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color.black.opacity(0.45))
            .overlay(shape.strokeBorder(accent.opacity(focused ? 0.8 : 0), lineWidth: 1))
    }
}
