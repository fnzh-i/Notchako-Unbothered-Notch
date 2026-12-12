import Foundation

#if DIRECT_DISTRIBUTION && (APPSTORE || APP_STORE)
#error("Conflicting distribution editions")
#endif

/// Existing editions keep their current locations. Direct never imports them implicitly.
enum EditionStorage {
    static var preferences: UserDefaults {
        #if DIRECT_DISTRIBUTION
        UserDefaults(suiteName: "dev.fnsh.notchako.direct")!
        #else
        .standard
        #endif
    }

    static var folderName: String {
        #if DIRECT_DISTRIBUTION
        "Notchako Direct"
        #else
        "Notchako"
        #endif
    }
}
