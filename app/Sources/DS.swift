import SwiftUI

/// Design tokens: one spacing scale, two radii, a few type roles. Every container uses these so
/// cards, rows and banners line up and feel like one app.
enum DS {
    enum Space { static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24 }
    enum Radius { static let row: CGFloat = 8, card: CGFloat = 12, banner: CGFloat = 14 }
    enum Typo {
        static let metric = Font.system(.title2, design: .rounded).weight(.semibold).monospacedDigit()
        static let section = Font.subheadline.weight(.semibold)
        static let meta = Font.caption
        static let tiny = Font.system(size: 11)   // smallest size allowed (contrast/legibility)
    }
}
