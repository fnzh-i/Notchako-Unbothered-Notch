import Foundation
import Testing
@testable import Notchako

@MainActor
@Suite struct EditionTests {
    @Test func startupPreferencesUseApplicationDomain() {
        // A named suite matching the running app's identifier can be nil.
        // This must remain safe before AppDelegate creates its model.
        #expect(EditionStorage.preferences === UserDefaults.standard)
        let preferences = Preferences()
        #expect(preferences.expandedWidth.isFinite)
    }

    @Test func storageMatchesEdition() {
        #if DIRECT_DISTRIBUTION
        #expect(EditionStorage.folderName == "Notchako Direct")
        #expect(ShelfStore.defaultFolder.path.contains("/Notchako Direct/Shelf"))
        #expect(AirDrop.folder.path.contains("/Notchako Direct/AirDrop"))
        #else
        #expect(EditionStorage.folderName == "Notchako")
        #endif
        // NotchWho is a companion app now: no build has a NotchWho tab of its own.
        #expect(!SettingsTab.allCases.map(\.rawValue).contains("NotchWho"))
        #if EXTENSION_HOST
        #expect(SettingsTab.allCases.contains(.extensions))
        #else
        #expect(!SettingsTab.allCases.map(\.rawValue).contains("Extensions"))
        #endif
    }

    #if DIRECT_DISTRIBUTION
    @Test func simultaneousEditionsRequireExplicitHandoff() {
        #expect(DirectEditionLaunch.conflicts(bundleID: "dev.fnsh.notchako", processID: 10, currentProcessID: 20))
        #expect(DirectEditionLaunch.conflicts(bundleID: "dev.fnsh.notchako.direct", processID: 10, currentProcessID: 20))
        #expect(!DirectEditionLaunch.conflicts(bundleID: "dev.fnsh.notchako.direct", processID: 20, currentProcessID: 20))
        #expect(!DirectEditionLaunch.conflicts(bundleID: "com.apple.finder", processID: 10, currentProcessID: 20))
        #expect(!DirectEditionLaunch.conflicts(bundleID: nil, processID: 10, currentProcessID: 20))
    }

    #endif
}
