import CoreText
import Foundation
import SwiftUI

/// The website's font (Plus Jakarta Sans, SIL Open Font License) bundled with the app for the Capro logo.
enum AppFonts {
    static func register() {
        let urls = (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
        for url in urls where url.lastPathComponent.hasPrefix("PlusJakartaSans") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Theme {
    /// The "Capro" wordmark, same as on the website (Plus Jakarta Sans Bold, slightly tight).
    static func logo(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-Bold", size: size) }
    static func logoSemi(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-SemiBold", size: size) }
}
