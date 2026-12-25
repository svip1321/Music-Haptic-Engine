import SwiftUI

extension View {
    /// Grouped forms shown in the main content column (settings and its
    /// pages) share the page canvas with every other page. On macOS the
    /// system grouped form caps its width, so a full-width equivalent is used.
    func pageFormStyle() -> some View {
        modifier(PageFormStyleModifier())
    }

    /// Rows need their own fill once the grouped backdrop is gone: iPad pages
    /// use the plain system background, which matches the default row fill.
    /// Apply to the Form's content (rows inherit it through sections).
    func pageFormRows() -> some View {
        modifier(PageFormRows())
    }

    /// Navigation rows inside a page form: native list rows on iOS, a
    /// full-width row with a disclosure chevron on macOS.
    func pageFormNavigationRow() -> some View {
        self
    }
}

private struct PageFormRows: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if colorScheme == .dark {
            content.listRowBackground(Color.black)
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            content.listRowBackground(Color(uiColor: .secondarySystemBackground))
        } else {
            content
        }
    }
}

private struct PageFormStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
        } else {
            content.formStyle(.grouped)
        }
    }
}

