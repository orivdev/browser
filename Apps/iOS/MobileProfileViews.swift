import BrowserCore
import BrowserEngine
import SwiftUI

extension Theme {
    func profileInk(_ color: ProfileColor?) -> Color {
        switch color {
        case .mulberry, nil: self.private
        case .ocean: accent
        case .fern: success
        case .amber: warning
        case .slate: textSecondary
        }
    }
}

/// The profiles on this iPhone, from Settings and from the tab grid's profile menu. Tapping one
/// switches to it. Its button opens the screen where it's renamed, archived or deleted.
struct MobileProfileChooser: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let controller: MobileController
    let profiles: MobileProfiles
    @State private var error: String?
    @State private var naming = false
    @State private var name = ""
    @State private var shown: UUID?
    @State private var archiving: BrowserProfile?
    @State private var deleting: BrowserProfile?

    private var active: [BrowserProfile] { profiles.profiles.filter { $0.archivedAt == nil } }
    private var archived: [BrowserProfile] { profiles.profiles.filter { $0.archivedAt != nil } }

    var body: some View {
        List {
            if let error { OrivErrorLabel(error).listRowBackground(theme.surfaceRaised) }
            Section {
                ForEach(active) { profile in row(profile) }
                Button(OrivStrings.newProfile, systemImage: "plus") { name = ""; naming = true }
                    .foregroundStyle(theme.accent).accessibilityIdentifier("newProfile")
            } footer: {
                Text("Each profile keeps tabs, history, bookmarks, settings and website logins separate on this device. Profiles are not locked accounts.")
            }.listRowBackground(theme.surfaceRaised)
            if !archived.isEmpty {
                Section("Archived") {
                    ForEach(archived) { profile in archivedRow(profile) }
                }.listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme).navigationTitle("Profiles").navigationBarTitleDisplayMode(.inline)
        .modifier(MobileSheetDone())
        .navigationDestination(item: $shown) { id in
            MobileProfileDetails(id: id, profiles: profiles)
        }
        .alert("New profile", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { attempt { try profiles.saveName(name, for: nil); controller.sheet = nil } }
        } message: { Text(MobileProfileDetails.nameRule) }
        .modifier(MobileProfileRemoval(profiles: profiles, archiving: $archiving, deleting: $deleting) { reason in
            error = reason
        })
    }

    private func attempt(_ operation: () throws -> Void) {
        do { try operation(); error = nil } catch { self.error = error.localizedDescription }
    }

    private func label(_ profile: BrowserProfile) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            ProfileIconView(icon: profile.displayIcon).foregroundStyle(theme.profileInk(profile.color))
                .frame(width: OrivSpacing.xxl, height: OrivSpacing.xxl)
                .background(theme.fill, in: .rect(cornerRadius: OrivRadius.control))
                .accessibilityHidden(true)
            Text(profile.name).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
            Spacer(minLength: .zero)
        }
        .frame(minHeight: OrivTarget.touch.height).contentShape(Rectangle())
        .alignmentGuide(.listRowSeparatorLeading) { _ in OrivSpacing.xxl + OrivSpacing.medium }
    }

    private func info(_ profile: BrowserProfile) -> some View {
        Button { shown = profile.id } label: {
            Image(systemName: "info.circle").font(OrivType.body).foregroundStyle(theme.accent)
                .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Edit \(profile.name)").accessibilityIdentifier("editProfile-\(profile.name)")
    }

    private func row(_ profile: BrowserProfile) -> some View {
        let isCurrent = profile.id == controller.profileID
        return HStack(spacing: OrivSpacing.small) {
            Button {
                guard !isCurrent else { return }
                // The sheet belongs to the profile being left.
                controller.sheet = nil
                profiles.select(profile)
            } label: {
                HStack(spacing: OrivSpacing.small) {
                    label(profile)
                    if isCurrent {
                        Image(systemName: "checkmark").font(OrivType.detail.weight(.semibold)).foregroundStyle(theme.accent).accessibilityHidden(true)
                    }
                }
            }
            // Borderless, so the two buttons of this row stay apart.
            .buttonStyle(.borderless)
            .accessibilityHint(isCurrent ? "" : "Switches to this profile")
            .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
            // Personal can't be renamed, archived or deleted.
            if !profile.isPersonal { info(profile) }
        }
        .swipeActions(allowsFullSwipe: false) {
            if profiles.canRemove(profile) {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = profile }
                    .accessibilityLabel("\(OrivStrings.deleteProfile) \(profile.name)")
                Button("Archive", systemImage: "archivebox") { archiving = profile }.tint(theme.warning)
                    .accessibilityLabel("Archive \(profile.name)")
            }
        }
        .contextMenu {
            if !profile.isPersonal { Button("Edit Profile", systemImage: "pencil") { shown = profile.id } }
            if profiles.canRemove(profile) {
                Button(OrivStrings.archiveProfile, systemImage: "archivebox") { archiving = profile }
                Button(OrivStrings.deleteProfilePrompt, systemImage: "trash", role: .destructive) { deleting = profile }
            }
        }
    }

    private func archivedRow(_ profile: BrowserProfile) -> some View {
        // In large text the buttons go under the name, which would otherwise break mid-word.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: .zero)) : AnyLayout(HStackLayout(spacing: OrivSpacing.small))
        return layout {
            label(profile).accessibilityElement(children: .combine)
            HStack(spacing: OrivSpacing.small) {
                Button("Restore") { profiles.restore(profile.id) }
                    .buttonStyle(.borderless).foregroundStyle(theme.accent)
                    .frame(minHeight: OrivTarget.touch.height)
                    .accessibilityLabel("Restore \(profile.name)")
                info(profile)
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = profile }
                .accessibilityLabel("\(OrivStrings.deleteProfile) \(profile.name)")
        }
        .contextMenu {
            Button(OrivStrings.restoreProfile, systemImage: "arrow.uturn.backward") { profiles.restore(profile.id) }
            Button(OrivStrings.deleteProfilePrompt, systemImage: "trash", role: .destructive) { deleting = profile }
        }
    }
}

/// One profile: its name, and archiving or deleting it.
struct MobileProfileDetails: View {
    static let nameRule = "Names must be unique and contain 1–40 characters."

    @Environment(\.browserTheme) private var theme
    let id: UUID
    let profiles: MobileProfiles
    @Environment(\.dismiss) private var dismiss
    // Asked from this screen: the list under it is off screen and can't show a question.
    @State private var archiving: BrowserProfile?
    @State private var deleting: BrowserProfile?
    @State private var renaming = false
    @State private var name = ""
    @State private var error: String?
    @State private var saved = 0

    var body: some View {
        List {
            if let profile = profiles.profiles.first(where: { $0.id == id }) {
                if let error { OrivErrorLabel(error).listRowBackground(theme.surfaceRaised) }
                Section {
                    HStack(spacing: OrivSpacing.medium) {
                        ProfileIconView(icon: profile.displayIcon).foregroundStyle(theme.profileInk(profile.color)).accessibilityHidden(true)
                        Text(profile.name).font(OrivType.headline).foregroundStyle(theme.text).accessibilityAddTraits(.isHeader)
                    }.frame(minHeight: OrivTarget.touch.height)
                    if !profile.isPersonal, profile.archivedAt == nil {
                        Button("Rename…") { name = profile.name; renaming = true }.accessibilityIdentifier("renameProfile")
                    }
                }.listRowBackground(theme.surfaceRaised)
                Section {
                    if profile.archivedAt != nil {
                        Button(OrivStrings.restoreProfile) { profiles.restore(profile.id) }.accessibilityIdentifier("restoreProfile")
                    } else {
                        Button(OrivStrings.archiveProfile) { archiving = profile }.disabled(!profiles.canRemove(profile))
                            .accessibilityIdentifier("archiveProfile")
                    }
                    DestructiveRow(title: OrivStrings.deleteProfilePrompt) { deleting = profile }.disabled(!profiles.canRemove(profile))
                        .accessibilityIdentifier("deleteProfile")
                } footer: {
                    if !profiles.canRemove(profile) { Text("You’re using this profile. Switch to another one to archive or delete it.") }
                    else if profile.archivedAt == nil { Text("An archived profile keeps its data and can be restored. Deleting removes everything in it.") }
                }.listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme).navigationTitle("Profile").navigationBarTitleDisplayMode(.inline)
        .modifier(MobileSheetDone())
        .alert("Rename profile", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                do { try profiles.saveName(name, for: id); error = nil; saved += 1 }
                catch { self.error = error.localizedDescription }
            }
        } message: { Text(Self.nameRule) }
        .modifier(MobileProfileRemoval(profiles: profiles, archiving: $archiving, deleting: $deleting) { reason in
            error = reason
            if reason == nil { dismiss() }
        })
        .sensoryFeedback(.success, trigger: saved)
    }
}

/// Asks before a profile is archived or deleted, saying what goes, and does it.
private struct MobileProfileRemoval: ViewModifier {
    let profiles: MobileProfiles
    @Binding var archiving: BrowserProfile?
    @Binding var deleting: BrowserProfile?
    /// Nil when it worked.
    let finished: (String?) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(archiving.map { "Archive \($0.name)?" } ?? "",
                                isPresented: Binding { archiving != nil } set: { if !$0 { archiving = nil } },
                                titleVisibility: .visible, presenting: archiving) { profile in
                Button("Archive Profile") {
                    do { try profiles.archive(profile.id); finished(nil) } catch { finished(error.localizedDescription) }
                }.accessibilityIdentifier("confirmArchiveProfile")
            } message: { _ in
                Text("Private tabs close and any unsaved edits in them are lost. Regular tabs and saved data come back when you restore this profile.")
            }
            .confirmationDialog(deleting.map { "Delete \($0.name)?" } ?? "",
                                isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                                titleVisibility: .visible, presenting: deleting) { profile in
                Button(OrivStrings.deleteProfile, role: .destructive) {
                    Task { @MainActor in
                        do { try await profiles.delete(profile); finished(nil) } catch { finished(error.localizedDescription) }
                    }
                }.accessibilityIdentifier("confirmDeleteProfile")
            } message: { _ in
                Text("This permanently deletes this profile’s tabs, history, bookmarks, website data, and synced records. Deletion reaches other devices when they sync. This can’t be undone.")
            }
    }
}

extension MobileProfiles {
    /// Personal always stays, and so does the profile in use.
    func canRemove(_ profile: BrowserProfile) -> Bool { !profile.isPersonal && profile.id != lastRegularProfileID }
}
