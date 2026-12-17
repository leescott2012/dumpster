import Foundation
import UIKit

// MARK: - App-wide enums
//
// The conversion spec puts these as nested types on AppState, but they are
// referenced by Theme + many views and must exist before AppState is rewritten.
// Phase 2 (AppState rewrite) will reference these directly — no nesting needed.

/// Where the status bar and Dynamic Island end, so content never sits under them.
enum ScreenInsets {
    static var top: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first?.windows.first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 50
    }
}

enum ColorMode: String, CaseIterable {
    case dark, day, system
}

enum PoolSize: String, CaseIterable {
    case small, medium, large

    var columnCount: Int {
        switch self {
        case .small:  return 6
        case .medium: return 4
        case .large:  return 2
        }
    }
}

enum FilterType: String, CaseIterable, Identifiable {
    case all, huji, used, videos, starred
    var id: String { rawValue }
}

enum PoolTab: String {
    case photos, captions, videos
}
