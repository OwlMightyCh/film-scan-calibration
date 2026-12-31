import FilmScanCore
import SwiftUI

/// Installs the conversion sheets into the shell's sheet host: existing files or
/// calibration results (12a, 12a2, 12a3) and the missing exposure prompt (12b).
@MainActor
public enum SheetRouter {
    public static func install() {
        SheetRegistry.shared.activeSheet = { store in
            let state = ConversionRunState(store: store)
            if state.existingFiles != nil {
                return AnyView(ExistingFilesSheet(store: store))
            }
            if state.missingExposure != nil {
                return AnyView(MissingExposureSheet(store: store))
            }
            return nil
        }
    }
}
