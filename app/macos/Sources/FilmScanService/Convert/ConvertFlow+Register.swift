import Foundation

/// Operation registration of the Convert flow's Setup group. The Measure,
/// Review and job-wide operations belong to the stages seam.
extension ConvertFlow {
    /// Reuse an existing convert flow in
    /// the context, else create one and store it.
    @discardableResult
    public static func register(
        _ ctx: Context, app: AppFlowLink? = nil,
        pictures: ConvertPictures = NothingDecodedConvertPictures(),
        stages: ConvertStages = ConvertStagesMeasure()
    ) -> ConvertFlow {
        if let existing = ctx.flow("convert") as? ConvertFlow {
            existing.registerSetupOps()
            existing.stages.registerOps(on: ctx, flow: existing)
            return existing
        }
        let flow = ConvertFlow(
            ctx: ctx, app: app, pictures: pictures, stages: stages)
        ctx.registerFlow("convert", flow)
        flow.registerSetupOps()
        stages.registerOps(on: ctx, flow: flow)
        return flow
    }

    func registerSetupOps() {
        let ctx = self.ctx
        func registerOp(
            _ name: String, params: [String] = [], required: Int = 0,
            errorName: String? = nil,
            _ body: @escaping (OpArgs) throws -> JSONValue
        ) {
            let method = errorName ?? name
            ctx.register(
                "convert." + name, params: params, required: required,
                onLoop: true, bound: true, errorName: "ConvertFlow." + method,
                body)
        }
        func voidOp(
            _ name: String, params: [String] = [], required: Int = 0,
            errorName: String? = nil,
            _ body: @escaping (OpArgs) throws -> Void
        ) {
            registerOp(name, params: params, required: required,
                       errorName: errorName) { args in
                try body(args)
                return .null
            }
        }
        func boolOp(
            _ name: String, params: [String] = [], required: Int = 0,
            errorName: String? = nil,
            _ body: @escaping (OpArgs) throws -> Bool
        ) {
            registerOp(name, params: params, required: required,
                       errorName: errorName) { args in
                .bool(try body(args))
            }
        }

        voidOp("load_folder", params: ["folder"], required: 1) { args in
            self.loadFolderRaw(try args.required("folder"))
        }
        voidOp("open_folder", params: ["folder"], required: 1) { args in
            self.loadFolderRaw(try args.required("folder"))
        }
        boolOp("set_family", params: ["family"]) { args in
            self.setFamily(args.value("family"))
        }
        boolOp("set_roll", params: ["name"]) { args in
            self.setRoll(args.value("name"))
        }
        boolOp("set_scan_mode", params: ["mode"], required: 1) { args in
            self.setScanMode(try args.required("mode"))
        }
        boolOp("set_orientation", params: ["mirror", "turns"]) { args in
            self.setOrientation(args.value("mirror"), args.value("turns"))
        }
        boolOp("rotate_left") { _ in self.rotateLeft() }
        boolOp("rotate_right") { _ in self.rotateRight() }
        boolOp("flip_h") { _ in self.flipH() }
        boolOp("flip_v") { _ in self.flipV() }
        boolOp("reset_orientation") { _ in self.resetOrientation() }
        boolOp("select_key", params: ["key"]) { args in
            try self.selectKey(args.value("key"))
        }
        boolOp("select_frame", params: ["frame_num"], required: 1) { args in
            self.selectFrame(try args.required("frame_num"))
        }
        boolOp("select_tile", params: ["tile_id"], required: 1) { args in
            self.selectTile(try args.required("tile_id"))
        }
        boolOp("previous_frame") { _ in self.previousFrame() }
        boolOp("next_frame") { _ in self.nextFrame() }
        boolOp("jump_to_frame", params: ["frame_num"], required: 1) { args in
            self.jumpToFrame(try args.required("frame_num"))
        }
        boolOp("set_flat", params: ["key"]) { args in
            try self.setFlat(args.value("key"))
        }
        boolOp("set_dmin", params: ["key"]) { args in
            try self.setDmin(args.value("key"))
        }
        boolOp("set_dmax", params: ["key"]) { args in
            try self.setDmax(args.value("key"))
        }
        boolOp("use_as_dmin", params: ["key"]) { args in
            try self.useAsDmin(args.value("key"))
        }
        boolOp("use_as_dmax", params: ["key"]) { args in
            try self.useAsDmax(args.value("key"))
        }
        boolOp("use_as_flat", params: ["key"]) { args in
            try self.useAsFlat(args.value("key"))
        }
        boolOp("apply_context_choice", params: ["key", "action"]) { args in
            let action: JSONValue? = args.has("action")
                ? args.raw("action") : .string("")
            return try self.applyContextChoice(
                args.value("key"), action: action)
        }
        registerOp("menu_spec", params: ["key"]) { args in
            try self.menuSpec(args.value("key"))
        }
        boolOp("set_output_folder", params: ["path"]) { args in
            self.setOutputFolder(args.value("path"))
        }
        boolOp("reset_output_folder") { _ in self.resetOutputFolder() }
        boolOp("set_subfolder", params: ["name", "immediate"]) { args in
            let name = args.value("name")
            let immediateRaw: JSONValue? = args.has("immediate")
                ? args.raw("immediate") : .bool(false)
            let immediate = immediateRaw?.isTruthy ?? false
            return self.setSubfolder(name, immediate: immediate)
        }
        boolOp("set_use_subfolder", params: ["value"]) { args in
            let raw: JSONValue? = args.has("value")
                ? args.raw("value") : .bool(true)
            return self.setUseSubfolder(raw)
        }
        voidOp("on_window_active") { _ in
            self.onWindowActive()
        }
        voidOp("refresh_settings") { _ in
            self.refreshSettings()
        }
        boolOp("set_zoom", params: ["mode", "actual", "percent"]) { args in
            self.setZoom(
                args.value("mode"), actual: args.value("actual"),
                percent: args.value("percent"))
        }
        boolOp(
            "set_view_metrics",
            params: [
                "tile_pixels", "preview_width", "dpr", "visible_frames",
                "sheet_visible", "screen_hidden",
            ]
        ) { args in
            try self.setViewMetrics(
                args.value("tile_pixels"), previewWidthRaw: args.value("preview_width"),
                dprRaw: args.value("dpr"), visibleFramesRaw: args.value("visible_frames"),
                sheetVisibleRaw: args.value("sheet_visible"),
                screenHiddenRaw: args.value("screen_hidden"))
        }
        boolOp("set_locked", params: ["locked"]) { args in
            let raw: JSONValue? = args.has("locked")
                ? args.raw("locked") : .bool(true)
            return self.setLocked(raw)
        }
        boolOp("start_conversion") { _ in
            self.startConversion()
        }
        boolOp("resolve_conflicts", params: ["action"]) { args in
            let action: JSONValue? = args.has("action")
                ? args.raw("action") : nil
            return try self.resolveConflicts(action)
        }
        voidOp("clear_cancelled_banner") { _ in
            self.clearCancelledBanner()
        }
        voidOp("pause_previews") { _ in
            self.pausePreviews()
        }
        voidOp("resume_previews") { _ in
            self.resumePreviews()
        }
    }
}
