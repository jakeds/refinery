import SwiftUI

struct SettingsFormSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .contentMargins(.top, -16, for: .scrollContent)
    }
}
