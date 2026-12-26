import AppKit
import BrowserCore
import SwiftUI
import UniformTypeIdentifiers

struct CrashNotice: View {
    let reports: CrashReports
    var body: some View {
        OrivBanner(message: "Oriv didn’t close normally last time.", dismiss: { reports.notice = false }) {
            Button("Report a Crash…") { reports.show() }.orivButton(.link)
            Button("Don’t Ask Again") { reports.asks = false }.orivButton(.quiet)
        }
    }
}

struct CrashReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.browserTheme) private var theme
    @State var report: CrashReport?
    @State var complete = false
    @State private var busy = false
    @State private var error: String?
    let openIssue: (URL) -> Void

    var body: some View {
        if let report {
            OrivSheet(title: "Review crash report", size: .large, height: 500, error: error) {
                Text("GitHub issues are public and require a GitHub account. Opening the issue sends the preview to GitHub in a regular tab. You choose whether to submit it there.")
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Report", selection: $complete) {
                    Text("GitHub preview").tag(false)
                    Text("Complete report").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Text(complete ? "Copy and Save include the complete report." : "Issue title — \(CrashReport.title)")
                    .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                ScrollView {
                    Text(verbatim: complete ? report.text : report.issueBody)
                        .font(OrivType.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(OrivSpacing.medium)
                }
                .id(complete)
                .background(theme.canvas, in: RoundedRectangle(cornerRadius: OrivRadius.control))
                .orivOutline(OrivRadius.control)
                .accessibilityLabel(complete ? "Complete report" : "Prefilled issue body")
            } actions: {
                OrivSheetCancel { dismiss() }
                OrivCopyButton(name: "Copy Complete Report", title: "Copy Complete Report", role: .secondary,
                               announcement: "Report copied") {
                    let took = Self.copy(report, to: .general)
                    error = took ? nil : "\(OrivStrings.couldNot("copy the report"))."
                    return took
                }
                Button("Save Complete Report…") { save(report) }.orivButton(.secondary)
                if complete {
                    Button("See GitHub Preview") { complete = false }.orivButton(.primary)
                } else {
                    Button("Open Issue on GitHub") {
                        dismiss()
                        openIssue(report.issueURL)
                    }.orivButton(.primary)
                }
            }
            .onDisappear { self.report = nil }
        } else {
            OrivSheet(title: "Report a crash", busy: busy, error: error) {
                Text("When an app crashes, macOS usually saves a report on this Mac. Oriv can’t read it until you choose the file.")
                Text("Choose the newest Oriv .ips file that matches the crash. If there’s no file, you may have used Force Quit. There’s nothing to send in that case.")
                Text("You’ll see exactly what you can share. Nothing is sent automatically.")
                    .foregroundStyle(theme.textSecondary)
            } actions: {
                OrivSheetCancel { dismiss() }
                Button("Choose Crash Report…") { choose() }.orivButton(.primary).disabled(busy)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        let filter = CrashFileFilter()
        panel.delegate = filter
        panel.directoryURL = CrashFileFilter.directory
        panel.allowedContentTypes = [UTType(filenameExtension: "ips") ?? .data]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "Choose"
        panel.message = "Choose an Oriv .ips file. Sort by Date Modified to find the latest report."
        busy = true
        error = nil
        Task {
            defer { busy = false; withExtendedLifetime(filter) {} }
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url, let id = Bundle.main.bundleIdentifier else { return }
            do {
                report = try await Task.detached(priority: .userInitiated) {
                    try CrashFileFilter.read(url, bundleID: id)
                }.value
            } catch CrashReport.Failure.notCrash {
                error = "This isn’t a crash report. Choose a crash file for Oriv."
            } catch CrashReport.Failure.wrongApp {
                error = "This report belongs to another app or a different copy of Oriv."
            } catch CrashReport.Failure.tooLarge {
                error = "Choose a crash report no larger than 20 MB."
            } catch {
                self.error = "Oriv couldn’t read this crash report. Choose another Oriv .ips file."
            }
        }
    }

    static func copy(_ report: CrashReport, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(report.text, forType: .string)
    }

    private func save(_ report: CrashReport) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Oriv Crash Report.txt"
        Task {
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
            do {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try report.text.write(to: url, atomically: true, encoding: .utf8)
                error = nil
            } catch { self.error = "Couldn’t save the report. Choose another location." }
        }
    }
}

final class CrashFileFilter: NSObject, NSOpenSavePanelDelegate {
    /// NSHomeDirectory is the sandbox. Give the system picker the account's real
    /// Library URL without enumerating the folder or requesting directory access.
    nonisolated static var directory: URL? {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        let count = buffer.count
        return buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(getuid(), &entry, bytes.baseAddress!, count, &result) == 0,
                  result != nil, let home = entry.pw_dir else { return nil }
            return URL(filePath: String(cString: home), directoryHint: .isDirectory)
                .appending(path: "Library/Logs/DiagnosticReports", directoryHint: .isDirectory)
        }
    }

    nonisolated func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || Self.accepts(url)
    }

    nonisolated static func accepts(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && url.lastPathComponent.hasPrefix("Oriv") && url.pathExtension == "ips"
    }

    nonisolated static func read(_ url: URL, bundleID: String) throws -> CrashReport {
        guard accepts(url) else { throw CrashReport.Failure.invalid }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CrashReport.Failure.invalid }
        let file = FileHandle(fileDescriptor: fd)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CrashReport.Failure.invalid }
        guard info.st_size <= CrashReport.fileLimit else { throw CrashReport.Failure.tooLarge }
        let data = try file.read(upToCount: CrashReport.fileLimit + 1) ?? Data()
        return try CrashReport(data: data, bundleID: bundleID)
    }
}
