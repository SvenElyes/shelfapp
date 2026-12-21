import SwiftUI

/// Small wrappers for iPhone-only view modifiers, so module code shared with the Mac app
/// doesn't need `#if os(iOS)` at every call site. On the Mac they do nothing.
extension View {
    /// Small title in the navigation bar (iPhone); the Mac has no large titles.
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
