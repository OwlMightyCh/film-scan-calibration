import FilmScanCore
import SwiftUI

/// Installs the Calibration workspace and inspector views (screens 07..11b)
/// on `CalibrationScreenRegistry`.
@MainActor
public enum CalibrationRouter {
    public static func install() {
        CalibrationScreenRegistry.shared.workspace = { store in
            workspace(store: store)
        }
        CalibrationScreenRegistry.shared.inspector = { store in
            inspector(store: store)
        }
    }

    private static func workspace(store: AppStore) -> AnyView {
        switch AppState(store: store).screen {
        case .calibrateSetup:
            return AnyView(CalibrateSetupView(store: store))
        case .calibrateRunning, .calibrateFailed:
            return AnyView(CalibrateRunningView(store: store))
        case .calibrateResults:
            return AnyView(CalibrateResultsView(store: store))
        default:
            return AnyView(EmptyView())
        }
    }

    private static func inspector(store: AppStore) -> AnyView {
        switch AppState(store: store).screen {
        case .calibrateSetup:
            return AnyView(CalibrateSetupInspector(store: store))
        case .calibrateRunning, .calibrateFailed:
            return AnyView(CalibrateRunningInspector(store: store))
        case .calibrateResults:
            return AnyView(CalibrateResultsInspector(store: store))
        default:
            return AnyView(EmptyView())
        }
    }
}
