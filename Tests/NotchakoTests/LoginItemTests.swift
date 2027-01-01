import AppKit
import ServiceManagement
import SwiftUI
import Testing
@testable import Notchako

@MainActor
private final class FakeLoginItemService: LoginItemServicing {
    enum Failure: Error { case denied }
    var isSupported = true
    var status: LoginItemStatus = .notRegistered
    var registerResult: LoginItemStatus = .enabled
    var unregisterResult: LoginItemStatus = .notRegistered
    var failRegister = false
    var failUnregister = false
    private(set) var registers = 0
    private(set) var unregisters = 0
    private(set) var settingsOpens = 0

    func register() throws {
        registers += 1
        status = registerResult
        if failRegister { throw Failure.denied }
    }
    func unregister() throws {
        unregisters += 1
        status = unregisterResult
        if failUnregister { throw Failure.denied }
    }
    func openSettings() { settingsOpens += 1 }
}

@MainActor @Suite struct LoginItemTests {
    @Test func mapsActualAppleStatusesAndNeverTreatsApprovalAsEnabled() {
        #expect(LoginItemStatus(.enabled) == .enabled)
        #expect(LoginItemStatus(.requiresApproval) == .requiresApproval)
        #expect(LoginItemStatus(.notRegistered) == .notRegistered)
        #expect(LoginItemStatus(.notFound) == .notFound)
        #expect(!LoginItemStatus.requiresApproval.isEnabled)
        #expect(!LoginItemStatus.requiresApproval.canToggle)
        #expect(LoginItemStatus.requiresApproval.canRemove)
    }

    @Test func readsActualStatusWithoutEnrollingAndReconcilesExternalChanges() {
        let service = FakeLoginItemService()
        let controller = LoginItemController(service: service)
        #expect(controller.status == .notRegistered)
        service.status = .enabled
        controller.refresh()
        #expect(controller.status == .enabled)
        service.status = .requiresApproval
        controller.refresh()
        #expect(controller.status == .requiresApproval)
        #expect(!controller.status.isEnabled)
        service.status = .notRegistered
        controller.refresh()
        #expect(controller.status == .notRegistered)
        #expect(service.registers == 0 && service.unregisters == 0 && service.settingsOpens == 0)
    }

    @Test func explicitToggleIsReversibleAndIdempotent() {
        let service = FakeLoginItemService()
        let controller = LoginItemController(service: service)
        controller.setEnabled(true)
        #expect(controller.status == .enabled)
        controller.setEnabled(true)
        #expect(service.registers == 1)
        controller.setEnabled(false)
        #expect(controller.status == .notRegistered)
        controller.setEnabled(false)
        #expect(service.unregisters == 1 && service.settingsOpens == 0)
    }

    @Test func pendingApprovalStaysOffAllowsExplicitSettingsAndRemoval() {
        let service = FakeLoginItemService()
        service.registerResult = .requiresApproval
        service.failRegister = true
        let controller = LoginItemController(service: service)
        controller.setEnabled(true)
        #expect(controller.status == .requiresApproval)
        #expect(!controller.status.isEnabled)
        #expect(controller.errorMessage == nil)
        #expect(service.settingsOpens == 0)
        controller.setEnabled(true) // don't register a second time while awaiting approval
        #expect(service.registers == 1)
        controller.openSettings()
        #expect(service.settingsOpens == 1)
        controller.setEnabled(false)
        #expect(controller.status == .notRegistered && service.unregisters == 1)
    }

    @Test func failedOrUnconfirmedOperationsKeepActualStatusAndShowHelp() {
        let service = FakeLoginItemService()
        service.registerResult = .notRegistered
        service.failRegister = true
        let controller = LoginItemController(service: service)
        controller.setEnabled(true)
        #expect(controller.status == .notRegistered && controller.errorMessage != nil)
        #expect(service.settingsOpens == 0)
        controller.refresh()
        #expect(controller.errorMessage != nil)
        service.status = .enabled // system changed independently
        controller.refresh()
        #expect(controller.errorMessage == nil && controller.status == .enabled)
        service.unregisterResult = .enabled
        controller.setEnabled(false)
        #expect(controller.status == .enabled && controller.errorMessage != nil)
        service.unregisterResult = .notRegistered
        controller.setEnabled(false)
        #expect(controller.status == .notRegistered && controller.errorMessage == nil)
    }

    @Test func notFoundIsOffAndExplicitlyRetryable() {
        let service = FakeLoginItemService()
        service.status = .notFound
        let controller = LoginItemController(service: service)
        controller.refresh()
        #expect(controller.status == .notFound && !controller.status.isEnabled)
        #expect(controller.status.canToggle && controller.status.canRegister)
        #expect(controller.status.accessibilityValue == "Off, login item not found")
        #expect(service.registers == 0 && service.unregisters == 0)
        controller.setEnabled(false)
        #expect(service.unregisters == 0)
        controller.setEnabled(true)
        #expect(service.registers == 1 && controller.status == .enabled)
        controller.setEnabled(true)
        #expect(service.registers == 1)
    }

    @Test func notFoundCanRequestApprovalAndCancel() {
        let service = FakeLoginItemService()
        service.status = .notFound
        service.registerResult = .requiresApproval
        service.failRegister = true
        let controller = LoginItemController(service: service)
        controller.setEnabled(true)
        #expect(service.registers == 1 && controller.status == .requiresApproval)
        #expect(!controller.status.isEnabled && controller.errorMessage == nil)
        #expect(service.settingsOpens == 0)
        controller.setEnabled(true)
        #expect(service.registers == 1)
        controller.setEnabled(false)
        #expect(service.unregisters == 1 && controller.status == .notRegistered)
    }

    @Test func notFoundFailedAndUnconfirmedRegistrationRemainsOffAndRetryable() {
        let service = FakeLoginItemService()
        service.status = .notFound
        service.registerResult = .notFound
        let controller = LoginItemController(service: service)
        service.failRegister = true
        controller.setEnabled(true)
        #expect(service.registers == 1 && controller.status == .notFound)
        #expect(!controller.status.isEnabled && controller.status.canToggle && controller.errorMessage != nil)
        service.failRegister = false
        controller.setEnabled(true)
        #expect(service.registers == 2 && controller.status == .notFound)
        #expect(!controller.status.isEnabled && controller.status.canToggle && controller.errorMessage != nil)
        service.registerResult = .enabled
        controller.setEnabled(true)
        #expect(service.registers == 3 && controller.status == .enabled && controller.errorMessage == nil)
        #expect(service.settingsOpens == 0 && service.unregisters == 0)
    }

    @Test func unsupportedUnavailableAndUnknownNeverMutate() {
        let service = FakeLoginItemService()
        service.isSupported = false
        let controller = LoginItemController(service: service)
        #expect(controller.status == .unavailable && !controller.canOpenSettings)
        controller.setEnabled(true)
        controller.openSettings()
        service.isSupported = true
        for state: LoginItemStatus in [.unknown] {
            service.status = state
            controller.refresh()
            #expect(controller.status == state && !controller.status.canToggle)
            controller.setEnabled(true)
            controller.setEnabled(false)
        }
        #expect(service.registers == 0 && service.unregisters == 0 && service.settingsOpens == 0)
    }

    @Test func actualSettingsRowRendersEveryStateAtBothWidthLimits() throws {
        let service = FakeLoginItemService()
        let controller = LoginItemController(service: service)
        for status: LoginItemStatus in [.enabled, .notRegistered, .requiresApproval, .notFound, .unknown] {
            service.status = status
            controller.refresh()
            for width: CGFloat in [480 - 36 - 24, 640 - 36 - 24] {
                let renderer = ImageRenderer(content: LoginItemSettingsRow(controller: controller)
                    .frame(width: width).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white).background(.black).environment(\.colorScheme, .dark))
                renderer.scale = 1
                let image = try #require(renderer.cgImage)
                #expect(image.width == Int(width))
                #expect(image.height >= 34)
                #expect(image.height <= 145)
            }
        }
        #expect(service.registers == 0 && service.unregisters == 0 && service.settingsOpens == 0)
    }

    @Test func actualGeneralSettingsRouteRendersStatusWithoutSystemMutation() throws {
        let suite = "notchako.login-item.layout.\(UUID())"
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let shelf = ShelfStore(store: store, folder: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        let layouts = LayoutStore(store: store)
        #if EXTENSION_HOST
        let (host, _, _) = makeTestHost()
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts, extensions: host)
        #else
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts)
        #endif
        model.isSnapshot = true
        model.state = .expanded
        model.page = .settings
        model.settingsTab = .general
        let service = FakeLoginItemService()
        let controller = LoginItemController(service: service)
        let statuses: [(String, LoginItemStatus)] = [("off", .notRegistered), ("on", .enabled), ("approval", .requiresApproval), ("not-found", .notFound)]
        for (label, status) in statuses {
            service.status = status
            controller.refresh()
            // The real General pane reports its intrinsic height to the notch;
            // derive the same measurement without opening a live window.
            let pane = ImageRenderer(content: GeneralPane(prefs: model.prefs, loginItem: controller)
                .frame(width: 504).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.white).background(.black).environment(\.colorScheme, .dark))
            pane.scale = 1
            let paneImage = try #require(pane.cgImage)
            model.recordSettingsPaneHeight(CGFloat(paneImage.height), for: .general)
            #expect(model.size.height <= 460)
            let renderer = ImageRenderer(content: NotchSettingsView(model: model, loginItem: controller)
                .frame(width: 540, height: model.settingsBodyHeight)
                .background(.black).environment(\.colorScheme, .dark))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == 540)
            #expect(image.height > 250)
            // Optional isolated QA artifact, never a production write path.
            if let output = ProcessInfo.processInfo.environment["NOTCHAKO_LOGIN_QA_OUTPUT"] {
                // ImageRenderer cannot paint the AppKit-backed ScrollView.
                // Capture the very same route pane content, without its scroll wrapper.
                let png = try #require(NSBitmapImageRep(cgImage: paneImage).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("general-login-\(label).png"))
            }
        }
        #expect(service.registers == 0 && service.unregisters == 0 && service.settingsOpens == 0)
    }

}
