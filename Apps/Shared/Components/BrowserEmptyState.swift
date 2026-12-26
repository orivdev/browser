import SwiftUI

/// What a list or pane shows instead of content: one calm sentence with an optional native action,
/// or what it is waiting for. Wraps rather than truncates at AX sizes.
struct BrowserEmptyState<Action: View>: View {
    private let message: String
    private let isLoading: Bool
    private let action: () -> Action
    @Environment(\.browserTheme) private var theme

    init(_ message: String, @ViewBuilder action: @escaping () -> Action) {
        self.init(message, isLoading: false, action: action)
    }

    private init(_ message: String, isLoading: Bool, action: @escaping () -> Action) {
        self.message = message
        self.isLoading = isLoading
        self.action = action
    }

    var body: some View {
        VStack(spacing: OrivSpacing.small) {
            if isLoading { ProgressView().accessibilityHidden(true) }
            Text(message).font(isLoading ? OrivType.detail : OrivType.body).foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            action()
        }
        .padding(OrivSpacing.xl).frame(maxWidth: .infinity)
    }
}

extension BrowserEmptyState where Action == EmptyView {
    init(_ message: String) { self.init(message) { EmptyView() } }

    /// “No results for “x”.”
    init(noResultsFor query: String) { self.init(OrivStrings.noResults(for: query)) }

    /// Says what is loading, such as “Loading website data…”.
    init(loading message: String) { self.init(message, isLoading: true) { EmptyView() } }
}

/// The first screen of a brand-new, empty Passwords vault, and nothing else: there the person has to
/// choose between two ways to begin. Everywhere else is `BrowserEmptyState`.
struct BrowserOnboardingState: View {
    struct Action {
        let title: String
        let symbol: String
        var identifier = ""
        let perform: () -> Void
    }

    @Environment(\.browserTheme) private var theme
    let symbol: String
    let title: String
    let message: String
    let primary: Action
    let secondary: Action

    var body: some View {
        PasswordsCenteredState(symbol: symbol, ink: theme.accent, title: title, message: message) {
            #if os(macOS)
            // As wide as the wider of the two, so they read as a pair.
            VStack(spacing: OrivSpacing.small) { buttons }.fixedSize(horizontal: true, vertical: false)
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OrivSpacing.small) { buttons }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: OrivSpacing.small) { buttons }
            }
            .controlSize(.large)
            #endif
        }
    }

    @ViewBuilder private var buttons: some View {
        button(primary, .primary)
        button(secondary, .secondary)
    }

    private func button(_ action: Action, _ role: OrivButtonRole) -> some View {
        Button(action: action.perform) {
            Label(action.title, systemImage: action.symbol).frame(maxWidth: .infinity)
        }
        .orivButton(role).accessibilityIdentifier(action.identifier)
    }
}

/// A failure inside a form or sheet: at the top of a scrolling iPhone form, right above the
/// actions of a Mac sheet.
struct OrivErrorLabel: View {
    @Environment(\.browserTheme) private var theme
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
        }
        #if os(macOS)
        .font(OrivType.caption)
        #else
        .font(OrivType.detail)
        #endif
        .foregroundStyle(theme.danger)
        .accessibilityElement(children: .combine)
    }
}
