import FilmScanCore
import SwiftUI

/// Installs the conversion screens (C1: Setup, Anchor merge, Measure; C2: Review, Running,
/// Done, Failure) into `ConversionScreenRegistry.shared`.
@MainActor
public enum ConversionRouter {
    public static func install() {
        ConversionScreenRegistry.shared.workspace = { store in
            workspace(for: store)
        }
        ConversionScreenRegistry.shared.inspector = { store in
            inspector(for: store)
        }
    }

    @MainActor
    private static func workspace(for store: AppStore) -> AnyView {
        switch AppState(store: store).screen {
        case .convertSetup:
            return AnyView(ConvertSetupView(store: store))
        case .convertMergingAnchors, .convertExposurePrompt:
            return AnyView(ConvertAnchorMergeView(store: store))
        case .convertROI:
            return AnyView(ConvertMeasureView(store: store))
        case .convertApprove:
            return AnyView(ConvertReviewView(store: store))
        case .convertBaking:
            return AnyView(ConvertRunningView(store: store))
        case .convertDone:
            return AnyView(ConvertDoneView(store: store))
        case .convertFailed:
            return AnyView(ConvertFailureView(store: store))
        default:
            return AnyView(EmptyView())
        }
    }

    @MainActor
    private static func inspector(for store: AppStore) -> AnyView {
        switch AppState(store: store).screen {
        case .convertSetup:
            return AnyView(ConvertSetupInspector(store: store))
        case .convertMergingAnchors, .convertExposurePrompt:
            return AnyView(ConvertAnchorMergeInspector(store: store))
        case .convertROI:
            return AnyView(ConvertMeasureInspector(store: store))
        case .convertApprove:
            return AnyView(ConvertReviewInspector(store: store))
        case .convertBaking:
            return AnyView(ConvertRunningInspector(store: store))
        case .convertDone:
            return AnyView(ConvertDoneInspector(store: store))
        case .convertFailed:
            return AnyView(ConvertFailureInspector(store: store))
        default:
            return AnyView(EmptyView())
        }
    }
}
