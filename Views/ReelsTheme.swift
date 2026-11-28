import SwiftUI

enum ReelsTheme {
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let ink = Color(nsColor: .labelColor)
    static let muted = Color(nsColor: .secondaryLabelColor)
    static let accent = Color.accentColor
    static let accentWash = Color.accentColor.opacity(0.10)
    static let heroTop = Color(red: 0.73, green: 0.89, blue: 0.97)
    static let heroBottom = Color(red: 0.89, green: 0.96, blue: 0.99)
    static let border = Color(nsColor: .separatorColor)
    static let success = Color(red: 0.10, green: 0.51, blue: 0.38)
    static let danger = Color(red: 0.70, green: 0.19, blue: 0.20)
}

struct ReelsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(18)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ReelsTheme.border.opacity(0.65), lineWidth: 1)
            }
    }
}
