#if DIRECT_UPDATER
import AppKit
import Sparkle
import Security
import SwiftUI

/// Owns Sparkle's standard verified updater. This object never downloads, extracts,
/// replaces applications, or stores update-signing credentials itself.
@MainActor
final class DirectUpdater: NSObject, ObservableObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = DirectUpdater()
    @Published private(set) var availableVersion: String?
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var canCheck = false
    @Published private(set) var configured = false
    private var controller: SPUStandardUpdaterController?
    private var observation: NSKeyValueObservation?
    private var reminder: NSPanel?

    /// Called after the real app has started. Dev tools and tests must not start
    /// a real network update cycle; an unconfigured package cannot enter here.
    func startConfigured() {
        guard Self.hasDeveloperIDSignature(), controller == nil,
              Bundle.main.bundleURL.pathExtension == "app",
              let info = Bundle.main.infoDictionary, DirectUpdatePolicy.configurationIsValid(info) else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        do {
            // Use the throwing updater method so invalid configuration does not
            // unexpectedly summon an updater-error window at launch.
            try controller.updater.start()
        } catch {
            self.controller = nil
            return
        }
        configured = true
        automaticallyChecks = controller.updater.automaticallyChecksForUpdates
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let allowed = change.newValue ?? false
            DispatchQueue.main.async { self?.canCheck = allowed }
        }
    }

    // Even a configured manually-built debug/ad-hoc bundle must never start Sparkle.
    private static func hasDeveloperIDSignature() -> Bool {
        #if DEBUG
        return false
        #else
        var code: SecCode?
        var requirement: SecRequirement?
        let expression = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(expression as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
        #endif
    }

    // User-made setting changes only; Sparkle owns persistence.
    func setAutomaticChecks(_ enabled: Bool) {
        guard configured, let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automaticallyChecks = updater.automaticallyChecksForUpdates
        if !automaticallyChecks { hideReminder() }
    }

    /// User is choosing to open the normal Sparkle consent/download/install UI.
    func checkForUpdates() {
        guard configured, let updater = controller?.updater, updater.canCheckForUpdates else { return }
        hideReminder()
        // This is user-initiated only, never from scheduled-check callbacks.
        NSApp.activate(ignoringOtherApps: true)
        updater.checkForUpdates()
    }

    /// Pin the signed application's feed even if old user defaults have an
    /// override. Never check a caller-provided or dynamically redirected feed.
    func feedURLString(for updater: SPUUpdater) -> String? {
        Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
    }

    /// Recheck both the signed feed status and our strict stable-release policy
    /// before Sparkle offers any item for approval or installation.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard permits(updateItem) else {
            throw NSError(domain: "dev.fnsh.notchako.direct.update", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The update is not an approved, newer Notchako Direct release."
            ])
        }
    }

    private func permits(_ item: SUAppcastItem) -> Bool {
        let installedBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let installedVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return DirectUpdatePolicy.permitsUpdate(displayVersion: item.displayVersionString, installedVersion: installedVersion,
                                                build: item.versionString, installedBuild: installedBuild,
                                                url: item.fileURL, bytes: item.contentLength,
                                                installationType: item.installationType,
                                                feedSignatureVerified: item.signingValidationStatus == .succeeded)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                               andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Manual checks always use Sparkle's own UI. Scheduled checks get our
        // small nonactivating reminder, including checks near startup.
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                    state: SPUUserUpdateState) {
        if handleShowingUpdate {
            hideReminder()
            return
        }
        guard !state.userInitiated, controller?.updater.automaticallyChecksForUpdates == true, permits(update) else { return }
        let version = update.displayVersionString
        let changed = availableVersion != version
        availableVersion = version
        if changed {
            presentReminder(version: version)
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        hideReminder()
    }

    func standardUserDriverWillFinishUpdateSession() {
        hideReminder()
        availableVersion = nil
    }

    /// Later dismisses only the reminder. The available version remains visible
    /// under About; the user can reopen Sparkle's still-pending update session.
    private func hideReminder() {
        reminder?.orderOut(nil)
        reminder = nil
    }

    private func presentReminder(version: String) {
        hideReminder()
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let size = CGSize(width: 310, height: 106)
        // The main notch panel is centered in its 760-point canvas. Reserve
        // that footprint even when currently collapsed, so updates never cover
        // the expanded Settings page. On narrow displays place the card lower.
        let x = max(screen.visibleFrame.minX + 14, screen.visibleFrame.maxX - size.width - 14)
        let clearsNotch = x >= screen.frame.midX + 380
        let top = clearsNotch ? screen.visibleFrame.maxY : screen.frame.maxY - 460
        let y = max(screen.visibleFrame.minY + 10, top - size.height - 10)
        guard y + size.height <= top else { return } // About remains usable on very short displays.
        let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = UpdateReminderHost(rootView: UpdateReminder(version: version, update: { [weak self] in
            self?.checkForUpdates()
        }, later: { [weak self] in self?.hideReminder() }))
        panel.orderFrontRegardless() // Nonactivating; never makeKey or activate here.
        reminder = panel
    }
}

private final class UpdateReminderHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct UpdateReminder: View {
    let version: String
    let update: () -> Void
    let later: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notchako \(version) available").font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    Text("Ready when you are.").font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            HStack(spacing: 8) {
                Spacer()
                PillButton("Later", symbol: "clock", action: later)
                PillButton("Update", symbol: "arrow.down.circle.fill", tint: .green, action: update)
            }
        }
        .padding(14)
        .frame(width: 310, height: 106)
        .foregroundStyle(.white)
        .background(.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}

struct DirectUpdateSettings: View {
    @ObservedObject var updater = DirectUpdater.shared

    var body: some View {
        if updater.configured {
            Card {
                Row("Automatically check for updates") {
                    LiquidToggle(isOn: Binding(get: { updater.automaticallyChecks }, set: updater.setAutomaticChecks))
                }
                Row(updater.availableVersion.map { "Version \($0) available" } ?? "Notchako Direct", labelsControl: false) {
                    PillButton(updater.availableVersion == nil ? "Check for Updates…" : "Update…",
                               symbol: "arrow.down.circle", tint: .green, action: updater.checkForUpdates)
                        .dimmed(!updater.canCheck)
                }
            }
        }
    }
}
#endif
