import SwiftUI

/// One-word wrappers for the few iOS-only modifiers, so views read the same on iPhone, iPad and Mac.
extension View {
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Text field for URLs and ids: URL keyboard, no auto-capitalisation.
    @ViewBuilder func urlInput() -> some View {
        #if os(iOS)
        keyboardType(.URL).textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder func noAutocapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    /// Mac sheets size to their content, and a List, Form or TextEditor has none, so they opened collapsed.
    @ViewBuilder func sheetSize(width: CGFloat = 520, height: CGFloat = 600) -> some View {
        #if os(macOS)
        frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        #else
        self
        #endif
    }

    /// A list row that acts as a button: plain on the Mac, where Form buttons otherwise get a grey bezel.
    func rowButton() -> some View {
        buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }

    @ViewBuilder func groupedListStyle() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.inset)
        #endif
    }
}

extension Color {
    #if os(iOS)
    static let groupedCard = Color(.secondarySystemGroupedBackground)
    static let tertiaryText = Color(.tertiaryLabel)
    #else
    static let groupedCard = Color(nsColor: .controlBackgroundColor)
    static let tertiaryText = Color(nsColor: .tertiaryLabelColor)
    #endif
}

/// "iPhone", "iPad" or "Mac", for copy like "encrypted on this iPhone".
enum Device {
    #if os(macOS)
    static let name = "Mac"
    static let tap = "Click"
    static let symbol = "laptopcomputer"
    #else
    static let tap = "Tap"
    static let symbol = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    static let name = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    #endif
}
