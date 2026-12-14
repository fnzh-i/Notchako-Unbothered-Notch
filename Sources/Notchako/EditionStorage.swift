import Foundation

#if DIRECT_DISTRIBUTION && (APPSTORE || APP_STORE)
#error("Conflicting distribution editions")
#endif

/// Existing editions keep their current locations. Direct never imports them implicitly.
enum EditionStorage {
    static var preferences: UserDefaults {
        // The app's bundle identifier already selects its preferences domain.
        // Opening that same identifier as a suite can return nil at launch.
        // Direct's distinct bundle identifier keeps its settings separate.
        .standard
    }

    static var folderName: String {
        #if DIRECT_DISTRIBUTION
        "Notchako Direct"
        #else
        "Notchako"
        #endif
    }
}
