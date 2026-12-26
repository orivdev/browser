import BrowserCore
import SwiftUI

extension ProfileColor {
    func tint(in theme: Theme) -> Color {
        switch self {
        case .mulberry: theme.textSecondary
        case .ocean: .blue
        case .fern: .green
        case .amber: .orange
        case .slate: .secondary
        }
    }
    var title: String { rawValue.capitalized }
}

extension ProfileIcon {
    /// Spoken name of a symbol, or the emoji itself.
    var title: String {
        switch kind {
        case .emoji(let value): value
        case .symbol(let name): Self.symbolTitles[name] ?? name.replacingOccurrences(of: ".", with: " ")
        }
    }
    private static let symbolTitles: [String: String] = [
        "person.crop.circle": "Personal", "briefcase": "Work", "graduationcap": "Study", "globe": "Travel",
        "paintbrush": "Creative", "house": "Home", "building.2": "Office", "laptopcomputer": "Laptop",
        "chevron.left.forwardslash.chevron.right": "Code", "hammer": "Build", "book": "Book", "books.vertical": "Library",
        "pencil": "Writing", "lightbulb": "Ideas", "atom": "Science", "heart": "Heart", "star": "Star",
        "sparkles": "Sparkles", "bolt": "Bolt", "flame": "Flame", "leaf": "Leaf", "pawprint": "Pets", "sun.max": "Sun",
        "moon": "Moon", "cloud": "Cloud", "airplane": "Airplane", "car": "Car", "map": "Map", "bag": "Shopping bag",
        "cart": "Shopping cart", "gamecontroller": "Games", "music.note": "Music", "film": "Film", "camera": "Camera",
        "theatermasks": "Theater", "dumbbell": "Fitness", "figure.run": "Running", "fork.knife": "Food",
        "cup.and.saucer": "Coffee", "gift": "Gift", "banknote": "Money", "chart.line.uptrend.xyaxis": "Finance",
        "stethoscope": "Health", "lock": "Private", "flag": "Flag",
    ]
}

/// Choose one of Oriv's symbols, or type or pick an emoji.
struct ProfileIconPicker: View {
    @Environment(\.browserTheme) private var theme
    @Binding var selection: ProfileIcon
    let tint: Color
    @State private var showing = false
    @State private var emoji = ""
    @FocusState private var emojiFocused: Bool
    private static let cell = OrivTarget.macToolbar.height
    private static let columns = Array(repeating: GridItem(.fixed(cell), spacing: OrivSpacing.xs), count: 10)

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: OrivSpacing.small) {
                ProfileIconView(icon: selection).font(.system(size: OrivIcon.rail)).foregroundStyle(tint)
                    .frame(width: OrivIcon.rail + OrivSpacing.xs, height: OrivIcon.rail + OrivSpacing.xs)
                Image(systemName: "chevron.up.chevron.down").font(OrivType.caption).foregroundStyle(theme.textSecondary)
            }
        }
        .accessibilityLabel("Icon: \(selection.title)")
        .accessibilityIdentifier("profileIconButton")
        .popover(isPresented: $showing, arrowEdge: .trailing) { grid }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            SectionHeader(title: "Emoji", kind: .content, ink: theme.textSecondary)
            LazyVGrid(columns: Self.columns, spacing: OrivSpacing.xs) {
                ForEach(ProfileIcon.suggestedEmoji, id: \.self) { value in
                    cell(ProfileIcon(rawValue: value)!) {
                        Text(verbatim: value).font(.system(size: OrivMacV3.SidebarLayout.profileTileEmojiSize))
                    }
                }
            }
            .accessibilityIdentifier("profileEmojiGrid")
            SectionHeader(title: "Symbols", kind: .content, ink: theme.textSecondary)
            LazyVGrid(columns: Self.columns, spacing: OrivSpacing.xs) {
                ForEach(ProfileIcon.symbols, id: \.self) { name in
                    let icon = ProfileIcon(rawValue: name)!
                    cell(icon) {
                        Image(systemName: name).font(OrivIcon.toolbarFont)
                            .foregroundStyle(selection == icon ? tint : theme.text)
                    }
                }
            }
            Divider()
            HStack(spacing: OrivSpacing.small) {
                TextField("Emoji", text: $emoji, prompt: Text("Type an emoji"))
                    .focused($emojiFocused)
                    .frame(width: 120)
                    .accessibilityIdentifier("profileEmojiField")
                    .onChange(of: emoji) { _, value in useEmoji(value) }
                Button("Emoji & Symbols…") {
                    emojiFocused = true
                    DispatchQueue.main.async { NSApp.orderFrontCharacterPalette(nil) }
                }.orivButton(.secondary)
            }
            if case .emoji(let value) = selection.kind {
                Text("Using \(value)").font(OrivType.caption).foregroundStyle(theme.textSecondary)
            }
        }
        .padding(OrivSpacing.medium)
        .onAppear { emoji = "" }
    }

    private func cell(_ icon: ProfileIcon, @ViewBuilder label: () -> some View) -> some View {
        let selected = selection == icon
        return Button { selection = icon; showing = false } label: {
            label()
                .frame(width: Self.cell, height: Self.cell)
                .modifier(ListSelection(selected: selected, fill: tint.opacity(0.16), drawsMarker: false))
                .overlay {
                    // An outline too, so the choice doesn't rest on a tint alone.
                    if selected { RoundedRectangle(cornerRadius: OrivRadius.control).strokeBorder(tint, lineWidth: OrivOutline.enhanced) }
                }
                .contentShape(Rectangle())
        }
        .orivButton(.quiet)
        .help(icon.title)
        .accessibilityLabel(icon.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Uses the last emoji typed or picked, so pasting over an earlier one replaces it.
    private func useEmoji(_ value: String) {
        guard let last = value.last, let icon = ProfileIcon.emoji(String(last)) else { return }
        selection = icon
    }
}

struct ProfileMenu: View {
    let profiles: BrowserProfiles
    let iconOnly: Bool
    let tabCount: Int
    let showsKeyboardFocus: Bool
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        Menu {
            ForEach(profiles.available) { profile in
                Button {
                    profiles.switchFromSidebar(profile.id, source: profiles.controller)
                } label: {
                    Label {
                        Text(profile.name + (profile.id == profiles.active.id ? " — Current" : ""))
                    } icon: {
                        profile.id == profiles.active.id ? Image(systemName: "checkmark") : profile.displayIcon.image(pointSize: 14)
                    }
                }
            }
            Divider()
            Button("Manage Profiles…", systemImage: "person.crop.rectangle.stack") { profiles.showManager = true }
        } label: {
            ProfileHeaderArtwork(profile: profiles.active, tabCount: tabCount, iconOnly: iconOnly)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .focused($focused)
        .modifier(SidebarFocusRing(visible: focused && showsKeyboardFocus, radius: OrivMacV3.Radius.row))
        .modifier(SidebarToneSurface(tone: hovered ? .hover : nil, radius: OrivMacV3.Radius.row))
        .onHover { hovered = $0 }
        .transformPreference(SidebarKeyboardFocusKey.self) { $0 = $0 || focused }
        .accessibilityLabel("Profile: \(profiles.active.name)")
        .accessibilityValue(SidebarTabs.countLabel(tabCount))
        .help("Switch profile in this window. Website logins, bookmarks and history are separate.")
    }
}

struct ProfileHeaderArtwork: View {
    @Environment(\.sidebarContrast) private var contrast
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.v3AppearanceMode) private var v3Mode
    let profile: BrowserProfile?
    let tabCount: Int
    var iconOnly = false
    var marksGeometry = true

    var body: some View {
        let mode = OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: scheme,
                                                    isPrivateWindow: v3Mode == .private)
        let increased = contrast == .increased
        let avatarShape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.profileAvatar, style: .continuous)
        let profileColor = profile?.color ?? .mulberry
        HStack(spacing: OrivSpacing.small) {
            ZStack {
                avatarShape.fill(OrivMacV3.Sidebar.profileAvatarBg(mode, profile: profileColor))
                if !increased, let rim = OrivMacV3.Sidebar.profileAvatarRim(mode) {
                    avatarShape.strokeBorder(rim, lineWidth: OrivOutline.hairline)
                } else if increased {
                    avatarShape.strokeBorder(OrivMacV3.Card.rimIncreasedContrast(mode), lineWidth: OrivOutline.hairline)
                }
                Group {
                    if let profile { ProfileIconView(icon: profile.displayIcon) } else { Image(systemName: "eyeglasses") }
                }
                    .font(OrivMacV3.Typography.detailSemibold)
                    .foregroundStyle(OrivMacV3.Sidebar.profileAvatarInk(mode, profile: profileColor))
            }
            .frame(width: OrivMacV3.SidebarLayout.profileAvatarSize, height: OrivMacV3.SidebarLayout.profileAvatarSize)
            .accessibilityHidden(true)
            if !iconOnly {
                Text(profile?.name ?? "Private")
                    .font(OrivMacV3.Typography.sidebarProfile)
                    .tracking(OrivMacV3.Typography.tightTracking)
                    .lineLimit(1)
                    .browserGeometryMarker("sidebarProfileNameGeometry", when: marksGeometry)
                Spacer(minLength: 0)
                if profile != nil {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(OrivMacV3.Typography.shortcutHint)
                        .foregroundStyle(OrivMacV3.Ink.tertiary(mode, onSidebar: true, increasedContrast: increased))
                }
            }
        }
        .foregroundStyle(OrivMacV3.Ink.primary(mode))
        .padding(.horizontal, OrivMacV3.SidebarLayout.tabRowPaddingHorizontal)
        .frame(height: OrivMacV3.SidebarLayout.profileHeight)
        .contentShape(Rectangle())
    }
}

struct ProfilesView: View {
    private struct Draft: Equatable {
        let name: String
        let color: ProfileColor
        let icon: ProfileIcon
        /// Only a new profile's look waits for its button. An existing one's applies at once.
        let chrome: ProfileChrome?
    }
    /// What leaves the editor, and waits for an answer when that would lose edits.
    private enum Step { case add, choose(BrowserProfile), open(UUID) }

    @Environment(\.browserTheme) private var theme
    let profiles: BrowserProfiles
    var canSwitch = true
    var inSettings = false
    /// Tells the sheet around the editor whether closing it would lose edits.
    var hasUnsavedEdits: Binding<Bool> = .constant(false)
    @State private var selectedID: UUID?
    @State private var creating = false
    @State private var name = ""
    @State private var color: ProfileColor = .mulberry
    @State private var icon = ProfileIcon(.person)
    @State private var chrome = ProfileChrome(appearance: .system, look: SidebarLook())
    /// The editor as it opened or was last saved.
    @State private var original: Draft?
    @State private var pendingStep: Step?
    @State private var message: String?
    @State private var archiveID: UUID?
    @State private var deleting: BrowserProfile?
    private var selected: BrowserProfile? { (profiles.available + profiles.archived).first { $0.id == selectedID } }
    /// A new profile, or an edit that differs from the saved profile.
    private var editorChanged: Bool {
        guard !creating, let selected else { return true }
        return name.trimmingCharacters(in: .whitespacesAndNewlines) != selected.name || color != selected.color
            || icon != selected.displayIcon
    }
    private var draft: Draft {
        Draft(name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color, icon: icon, chrome: creating ? chrome : nil)
    }
    /// The look applies as it's chosen, as it does in Settings → Appearance.
    private var liveChrome: Binding<ProfileChrome> {
        Binding(get: { chrome }, set: { value in
            chrome = value
            if !creating, let selected { profiles.setChrome(value, for: selected) }
        })
    }
    /// Compared with what the editor opened with, so an untouched new profile, or one renamed on another
    /// device meanwhile, has nothing to lose.
    private var hasEdits: Bool { original.map { $0 != draft } ?? false }
    var body: some View {
        HStack(spacing: OrivSpacing.medium) {
            if inSettings {
                profileList.settingsGroupSurface()
                    .padding(.leading, MacSettingsLayout.formHorizontalInset)
                    .padding(.vertical, MacSettingsLayout.formVerticalInset)
            } else {
                profileList.padding(.vertical, OrivSpacing.medium)
                Divider()
            }
            if inSettings {
                SettingsForm { editorSections }
            } else {
                Form { editorSections }.formStyle(.grouped)
            }
        }
        .onAppear { if selectedID == nil && !creating { choose(profiles.active) } }
        .onChange(of: hasEdits, initial: true) { _, edited in hasUnsavedEdits.wrappedValue = edited }
        .confirmationDialog(OrivStrings.discardChanges, isPresented: Binding(get: { pendingStep != nil }, set: { if !$0 { pendingStep = nil } }),
                            presenting: pendingStep) { step in
            Button(OrivStrings.discard, role: .destructive) { take(step) }
            Button(OrivStrings.keepEditing, role: .cancel) {}
        }
        .sheet(item: $deleting) { profile in
            DeleteProfileConfirmation(profile: profile) {
                Task { @MainActor in
                    do { try await profiles.delete(profile); choose(profiles.active) }
                    catch { message = error.localizedDescription }
                }
            }
        }
        .confirmationDialog("Archive this profile?", isPresented: Binding(get: { archiveID != nil }, set: { if !$0 { archiveID = nil } })) {
            Button("Archive Profile", role: .destructive) { if let archiveID { perform { try profiles.archive(archiveID) } }; archiveID = nil }
        } message: { Text("Regular tabs and data are saved. Private tabs close. Restore the profile from this screen to find its files.") }
    }
    private var profileList: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            SectionHeader(title: "Profiles", kind: .content, ink: theme.text)
            ScrollView {
                VStack(spacing: OrivSpacing.xs) {
                    ForEach(profiles.available) { profile in profileRow(profile) }
                    if !profiles.archived.isEmpty {
                        SectionHeader(title: "Archived", kind: .sidebar)
                            .padding(.top, OrivSpacing.large)
                        ForEach(profiles.archived) { profile in profileRow(profile) }
                    }
                }
            }
            Button(OrivStrings.newProfile, systemImage: "plus") { leaveEditor(for: .add) }.orivButton(.secondary).disabled(!profiles.canModify)
                .browserGeometryMarker("addProfileButton")
        }
        .frame(width: 175)
    }

    @ViewBuilder private var editorSections: some View {
        editorGroup(creating ? "New profile" : selected?.name ?? "Choose a profile", anchor: SettingsEntry.profileEditor,
                    detail: "Profiles keep website logins, tabs, history, settings, and bookmarks separate. Anyone using this Mac account can switch profiles. Apple Passwords and saved files use the same macOS account.") {
            LabeledContent("Name") {
                TextField("Profile name", text: $name).labelsHidden()
                    // oriv:raw-metric Matches the width of the Icon and Color controls' column.
                    .frame(maxWidth: 200)
                    .accessibilityIdentifier("profileNameField")
            }
            LabeledContent("Icon") {
                ProfileIconPicker(selection: $icon, tint: color == .mulberry ? theme.private : color.tint(in: theme))
            }
            Picker(OrivStrings.profileColor, selection: $color) {
                ForEach(ProfileColor.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            ProfileLookEditor(look: liveChrome.look, appearance: liveChrome.appearance, profileColor: color,
                              showsAppearancePicker: true)
                .padding(.vertical, OrivSpacing.xs)
            SettingRow(detail: profiles.notice) {
                Button(creating ? "Create Profile" : "Save Changes", action: saveProfile)
                    .orivButton(.primary)
                    .disabled(!profiles.canModify || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !editorChanged)
            }
            if let message {
                OrivErrorLabel(message)
                    .accessibilityIdentifier("profileEditorMessage")
            }
        }
        if let selected, selected.id != profiles.active.id, canSwitch || !selected.isPersonal {
            editorGroup("Profile actions", detail: "Archiving hides a profile. Its tabs, bookmarks, history and website data return when you restore it.") {
                if selected.archivedAt != nil {
                    Button(OrivStrings.restoreProfile) { perform { try profiles.restore(selected.id) } }
                        .orivButton(.secondary).disabled(!profiles.canModify)
                } else {
                    if canSwitch {
                        Button("Switch to Profile") {
                            leaveEditor(for: .open(selected.id))
                        }.orivButton(.secondary)
                    }
                    if !selected.isPersonal {
                        Button(OrivStrings.archiveProfile, role: .destructive) { archiveID = selected.id }
                            .orivButton(.destructive).disabled(!profiles.canModify)
                    }
                }
                if !selected.isPersonal {
                    Button(OrivStrings.deleteProfilePrompt, role: .destructive) { deleting = selected }
                        .orivButton(.destructive).disabled(!profiles.canModify)
                    if inSettings, profiles.continuity.state.enabled {
                        Text("Deletion reaches other devices when they sync.")
                            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func editorGroup<Content: View>(_ title: String, anchor: String? = nil, detail: String,
                                                         @ViewBuilder content: @escaping () -> Content) -> some View {
        if inSettings {
            SettingsGroup(title, detail: detail, anchor: anchor, content: content)
        } else {
            Section(content: content, header: { Text(title) }, footer: { Text(detail) })
        }
    }

    private func saveProfile() {
        perform {
            if creating {
                let created = try profiles.create(name: name, color: color, icon: icon)
                profiles.setChrome(chrome, for: created)
                choose(created)
            } else if let selected {
                try profiles.update(selected.id, name: name, color: color, icon: icon)
                original = draft
            }
        }
    }

    private func leaveEditor(for step: Step) {
        if hasEdits { pendingStep = step } else { take(step) }
    }
    private func take(_ step: Step) {
        switch step {
        case .add: startNewProfile()
        case .choose(let profile): choose(profile)
        case .open(let id):
            // Close the manager before checking for other open editors.
            profiles.pendingSelection = id
            profiles.showManager = false
        }
    }
    private func startNewProfile() {
        selectedID = nil; creating = true
        edit(name: "", color: .ocean,
             icon: ProfileIcon.unusedSuggestion(avoiding: (profiles.available + profiles.archived).map(\.displayIcon)),
             chrome: ProfileChrome(appearance: profiles.controller.appearance, look: SidebarLook(color: .profile)))
    }
    private func edit(name: String, color: ProfileColor, icon: ProfileIcon, chrome: ProfileChrome) {
        self.name = name; self.color = color; self.icon = icon; self.chrome = chrome
        original = Draft(name: name, color: color, icon: icon, chrome: creating ? chrome : nil)
        message = nil
    }

    private func profileRow(_ profile: BrowserProfile) -> some View {
        Button { leaveEditor(for: .choose(profile)) } label: {
            HStack(spacing: OrivSpacing.small) {
                ProfileIconView(icon: profile.displayIcon)
                    .foregroundStyle(inSettings && profile.color == .mulberry
                                     ? theme.private : profile.color.tint(in: theme))
                    .frame(width: OrivSpacing.larger)
                VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                    Text(profile.name).font(OrivType.body).lineLimit(1)
                    if profile.id == profiles.active.id { Badge(text: "Current profile", padsLabel: false) }
                    else if let count = profiles.loadedController(profile.id)?.downloads.items.filter({ !$0.isFinished }).count, count > 0 {
                        Badge(text: OrivStrings.count(count, "active download", "active downloads"), kind: .count, padsLabel: false)
                    }
                }
                Spacer(minLength: 0)
            }.padding(OrivSpacing.medium).frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ListSelection(selected: selectedID == profile.id))
        }.orivButton(.quiet)
            .browserGeometryMarker("profileRow-\(profile.id)")
            .accessibilityLabel(profile.name + (profile.id == profiles.active.id ? ", current profile" : ""))
            .accessibilityAddTraits(selectedID == profile.id ? [.isSelected] : [])
    }
    private func choose(_ profile: BrowserProfile) {
        selectedID = profile.id; creating = false
        edit(name: profile.name.trimmingCharacters(in: .whitespacesAndNewlines), color: profile.color,
             icon: profile.displayIcon, chrome: profiles.savedChrome(for: profile))
    }
    private func perform(_ body: () throws -> Void) { do { try body(); message = nil } catch { message = error.localizedDescription } }
}

struct ProfilesSheet: View {
    @Environment(\.browserTheme) private var theme
    let profiles: BrowserProfiles
    @Environment(\.dismiss) private var dismiss
    @State private var hasUnsavedEdits = false
    @State private var confirmDiscard = false
    var body: some View {
        // Two panes, so Done is at the top as in the Library.
        VStack(alignment: .leading, spacing: OrivSpacing.large) {
            HStack(alignment: .top) {
                OrivSheetHeader(title: "Profiles")
                Spacer(minLength: OrivSpacing.small)
                OrivSheetDone { if hasUnsavedEdits { confirmDiscard = true } else { dismiss() } }
                    .browserGeometryMarker("profilesDoneButton")
            }
            ProfilesView(profiles: profiles, hasUnsavedEdits: $hasUnsavedEdits)
        }
        .modifier(OrivMaterial.sheet)
        .padding(OrivLayout.sheetPadding)
        .frame(width: OrivSheet<EmptyView, EmptyView>.Size.large.rawValue, height: OrivMacV3.LookEditor.profilesSheetHeight)
        .confirmationDialog(OrivStrings.discardChanges, isPresented: $confirmDiscard) {
            Button(OrivStrings.discard, role: .destructive) { dismiss() }
            Button(OrivStrings.keepEditing, role: .cancel) {}
        }
    }
}
