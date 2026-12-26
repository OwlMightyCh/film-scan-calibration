import Foundation

extension ConvertFlow {
    // MARK: - Setup snapshot

    func frameTileItems() -> [JSONValue] {
        var items: [JSONValue] = []
        let selected = selectedKey
        for (idx, key) in model.order.enumerated() {
            let fk = fk(key)
            let number = model.frameNumber(key)
            let hint = "tile-\(idx)"
            let tile = pictures.tile(key, files: fk, hint: hint)
            let failed = tile.failed
            let source = tile.source
            var kind: String?
            if source == "canvas" || source == "tile" {
                kind = tile.kind
            }
            let image: JSONValue = tile.image.map { .object($0) } ?? .null
            let label = number.map { String($0) } ?? model.flatStem(key)
            var item = JSONObject()
            item["id"] = .int(idx)
            item["key"] = .string(key)
            item["files"] = .array(fk.map { .string($0) })
            item["number"] = .intOrNull(number)
            item["label"] = .string(label)
            item["stem"] = .string(model.flatStem(key))
            item["span"] = .string(ConvertText.span(model.files(key)))
            item["badge"] = model.badge(key).map { .string($0) } ?? .null
            item["warning"] = .bool(warningKeys.contains(key))
            item["selected"] = .bool(key == selected)
            item["flat"] = .bool(key == model.flat)
            item["no_preview"] = .bool(failed)
            item["decode_failed"] = .bool(failed)
            item["decoding"] = .bool(!tile.hasBase && !failed)
            item["source"] = source.map { .string($0) } ?? .null
            item["kind"] = kind.map { .string($0) } ?? .null
            item["image"] = image
            let menu = (try? model.menuSpec(KeyArg(.string(key)))) ?? []
            item["menu"] = .array(menu.map { .object($0.toJSON()) })
            items.append(.object(item))
        }
        return items
    }

    func previewSnapshot() -> JSONValue {
        let selected = selectedKey
        guard let selected = selected, model.filesByKey[selected] != nil else {
            var out = JSONObject()
            out["selected_key"] = .null
            out["selected_frame"] = .null
            out["image"] = .null
            out["empty_message"] = .string("Decoding\u{2026}")
            out["status"] = .string("")
            out["caption_left"] = .string("")
            out["caption_right"] = .string("")
            out["caption_warn"] = .bool(false)
            out["full_size"] = .null
            out["refining"] = .bool(false)
            out["no_preview"] = .bool(false)
            out["zoom_actual"] = .bool(zoomActual)
            out["exif"] = .array([])
            return .object(out)
        }
        let fk = fk(selected)
        let caption = captionFor(key: selected)
        let preview = pictures.preview(selected, files: fk, hint: "preview")
        let image: JSONValue = preview.hasBase
            ? (preview.image.map { .object($0) } ?? .null) : .null
        var fullSize: JSONValue = .null
        if preview.hasBase, let size = preview.fullSize {
            fullSize = .array([.int(size.width), .int(size.height)])
        }
        let exif = exifCache[fk] ?? .array([])
        var out = JSONObject()
        out["selected_key"] = .string(selected)
        out["selected_frame"] = .intOrNull(model.frameNumber(selected))
        out["image"] = image
        out["empty_message"] = .string(preview.emptyMessage)
        out["status"] = .string(preview.status)
        out["caption_left"] = .string(caption.left)
        out["caption_right"] = .string(caption.right)
        out["caption_warn"] = .bool(caption.warn)
        out["full_size"] = fullSize
        out["refining"] = .bool(preview.status == "Refining\u{2026}")
        out["no_preview"] = .bool(preview.noPreview)
        out["zoom_actual"] = .bool(zoomActual)
        out["exif"] = exif
        return .object(out)
    }

    func combosSnapshot() -> JSONValue {
        var scanItems: [JSONValue] = []
        for (label, value) in ConvertConstants.scanModes {
            var item = JSONObject()
            item["label"] = .string(label)
            item["value"] = .string(value)
            item["selected"] = .bool(value == model.mode)
            scanItems.append(.object(item))
        }
        var flatItems: [JSONValue] = []
        let currentFlat = model.flat
        if let flat = currentFlat {
            var item = JSONObject()
            item["label"] = .string(model.flatLabel())
            item["value"] = .string(flat)
            item["key"] = .string(flat)
            item["enabled"] = .bool(true)
            item["tooltip"] = .string("")
            item["checked"] = .bool(true)
            item["selected"] = .bool(true)
            flatItems.append(.object(item))
        }
        var noneItem = JSONObject()
        noneItem["label"] = .string("None")
        noneItem["value"] = .null
        noneItem["key"] = .null
        noneItem["item_data"] = .string(ConvertConstants.noFlat)
        noneItem["enabled"] = .bool(true)
        noneItem["tooltip"] = .string("")
        noneItem["checked"] = .bool(false)
        noneItem["selected"] = .bool(currentFlat == nil)
        flatItems.append(.object(noneItem))
        for key in model.frameKeys() {
            let n = model.frameNumber(key)
            let allowed = (try? model.canBeFlat(KeyArg(.string(key)))) ?? false
            let reason = allowed
                ? "" : ((try? model.flattenReason(KeyArg(.string(key)))) ?? "")
            var item = JSONObject()
            item["label"] = .string("Frame \(n ?? 0)")
            item["value"] = .string(key)
            item["key"] = .string(key)
            item["enabled"] = .bool(allowed)
            item["tooltip"] = .string(reason)
            item["checked"] = .bool(false)
            item["selected"] = .bool(false)
            flatItems.append(.object(item))
        }
        var dminItems: [JSONValue] = []
        for key in model.frameKeys() {
            let n = model.frameNumber(key)
            var item = JSONObject()
            item["label"] = .string("Frame \(n ?? 0)")
            item["value"] = .string(key)
            item["selected"] = .bool(key == model.dmin)
            dminItems.append(.object(item))
        }
        var dmaxItems: [JSONValue] = []
        var dmaxNone = JSONObject()
        dmaxNone["label"] = .string("None")
        dmaxNone["value"] = .null
        dmaxNone["selected"] = .bool(model.dmax == nil)
        dmaxItems.append(.object(dmaxNone))
        for key in model.frameKeys() {
            let n = model.frameNumber(key)
            var item = JSONObject()
            item["label"] = .string("Frame \(n ?? 0)")
            item["value"] = .string(key)
            item["selected"] = .bool(key == model.dmax)
            dmaxItems.append(.object(item))
        }
        var out = JSONObject()
        out["scan"] = .array(scanItems)
        out["flat"] = .array(flatItems)
        out["dmin"] = .array(dminItems)
        out["dmax"] = .array(dmaxItems)
        return .object(out)
    }

    func outputSnapshot() -> JSONValue {
        var resultData: JSONValue = .null
        if let result = outputResult {
            var item = JSONObject()
            item["path"] = result.path.map { .string($0) } ?? .null
            item["problem"] = result.problem.map { .string($0) } ?? .null
            item["volume"] = .string(result.volume.isEmpty ? "" : result.volume)
            item["report"] = .bool(result.report)
            resultData = .object(item)
        }
        let defaultFolder = libraryDefaultDisplay
        let resetVisible = !ConvertText.samePath(outputFolder, defaultFolder)
        let rawFolder = outputFolderRaw()
        let submitText = outputUseSubfolder ? outputSubfolder : ""
        var out = JSONObject()
        out["folder"] = .string(outputFolder)
        out["folder_raw"] = .string(rawFolder)
        out["folder_display"] = .string(outputFolder)
        out["subfolder"] = outputSubfolderValue().map { .string($0) } ?? .null
        out["raw_subfolder"] = .string(outputSubfolder)
        out["use_subfolder"] = .bool(outputUseSubfolder)
        out["subfolder_field"] = .string(submitText)
        out["subfolder_placeholder"] = .string("Straight into the folder")
        out["subfolder_follows_name"] = .bool(subfolderFollowsName)
        out["folder_customised"] = .bool(folderCustomised)
        out["default_folder"] = .string(defaultFolder)
        out["reset_visible"] = .bool(resetVisible)
        out["reset_enabled"] = .bool(resetVisible && !locked)
        out["target_path"] = .string(targetPath())
        out["create_folder"] = .bool(outputCreateFolder())
        out["fresh"] = .bool(outputFresh)
        out["pending"] = .bool(outputPendingGen != nil)
        out["folder_error"] = .string(outputFolderErr)
        out["subfolder_error"] = .string(outputSubErr)
        out["blocker"] = .string(outputBlocker)
        out["result"] = resultData
        return .object(out)
    }

    func checksRawList() -> [JSONValue] {
        combinedChecks.map { check in
            var item = JSONObject()
            item["level"] = .string(check.level)
            item["code"] = .string(check.code)
            item["text"] = .string(check.text)
            item["frame"] = .intOrNull(check.frame)
            return .object(item)
        }
    }

    func setupSnapshot() -> JSONValue {
        let tiles = frameTileItems()
        let preview = previewSnapshot()
        let sheetSelectedId: JSONValue
        if let selected = selectedKey {
            sheetSelectedId = .intOrNull(idForKey(selected))
        } else {
            sheetSelectedId = .null
        }
        let total = model.frameCount()
        let navLabel: String
        if selectedKey == nil || !model.order.contains(selectedKey!) {
            navLabel = total == 0 ? "0 of 0" : "- of \(total)"
        } else {
            let n = model.frameNumber(selectedKey)
            navLabel = n == nil ? "Flat" : "\(n!) of \(total)"
        }
        let headerNote: String
        if preflightLoading {
            headerNote = "Reading scan folder\u{2026}"
        } else if total == 0 {
            headerNote = "No frames to preview"
        } else {
            headerNote = ""
        }
        let top = topBarText()
        var checksRowsValue = checksRows()
        let rawChecks = checksRawList()
        checksRowsValue["raw"] = .array(rawChecks)
        let reasons = blockerReasons()
        var preflightData: JSONValue = .null
        if let pf = preflight {
            var pfObj = JSONObject()
            pfObj["files"] = .array(pf.files.map { .string($0) })
            pfObj["frames"] = .array(pf.frames.map { frame in
                .array(frame.map { .string($0) })
            })
            if let flats = pf.flats, !flats.isEmpty {
                pfObj["flats"] = .array(flats.map { .string($0) })
            } else {
                pfObj["flats"] = .null
            }
            pfObj["checks"] = .array(rawChecks)
            pfObj["sets"] = .array(pf.sets.map { set in
                var item = JSONObject()
                item["files"] = .array(set.files.map { .string($0) })
                item["flat"] = .bool(set.flat)
                item["frame"] = .intOrNull(set.frame)
                return .object(item)
            })
            preflightData = .object(pfObj)
        }
        var filesByKey = JSONObject()
        for key in model.order {
            filesByKey[key] = .array(model.files(key).map { .string($0) })
        }
        var rollEdit = JSONObject()
        rollEdit["text"] = .string(rollText)
        let rollProblemPresent = !(rollProblem ?? "").isEmpty
        rollEdit["state"] = .string(rollProblemPresent ? "error" : "")
        rollEdit["error"] = .string(rollProblem ?? "")
        var orientationJSON = JSONObject()
        orientationJSON["mirror"] = .bool(orientation.mirror)
        orientationJSON["turns"] = .int(orientation.turns)
        orientationJSON["label"] = .string(orientation.label)
        orientationJSON["is_default"] = .bool(orientation.isDefault)
        orientationJSON["portrait"] = .bool(orientation.portrait)
        var orientationUI = JSONObject()
        orientationUI["label"] = .string(orientation.label)
        orientationUI["is_default"] = .bool(orientation.isDefault)
        orientationUI["reset_visible"] = .bool(!orientation.isDefault)
        orientationUI["reset_enabled"] = .bool(!orientation.isDefault && !locked)
        var frameLabel = JSONObject()
        frameLabel["text"] = .string(navLabel)
        var sheet = JSONObject()
        sheet["header_note"] = .string(headerNote)
        sheet["selected_frame"] = sheetSelectedId
        sheet["count"] = .int(model.order.count)
        sheet["tiles"] = .array(tiles)
        let phase = loadingPhase()
        var footer = JSONObject()
        footer["primary_label"] = .string("Start conversion")
        footer["primary_enabled"] = .bool(startEnabled)
        footer["note"] = footerNote.map { .string($0) } ?? .null
        footer["note_status"] = footerNoteStatus.map { .string($0) } ?? .null
        footer["loading_phase"] = phase.map { .string($0) } ?? .null
        footer["blockers"] = .array(reasons.map { .string($0) })
        var topBar = JSONObject()
        topBar["title"] = .string(top.name)
        topBar["subtitle"] = .string(top.parts)
        var picturesJSON = JSONObject()
        picturesJSON["inflight"] = .int(pictures.inflight)
        picturesJSON["quick_inflight"] = .int(pictures.quickInflight)
        picturesJSON["full_inflight"] = .bool(pictures.fullInflight)
        picturesJSON["tile_side"] = .int(tileSide)
        var out = JSONObject()
        out["folder"] = .string(folder ?? "")
        out["folder_display"] = .string(folder.map { ConvertText.displayPath($0) } ?? "")
        out["roll"] = .string(rollText)
        out["roll_edit"] = .object(rollEdit)
        out["family"] = family.map { .string($0) } ?? .null
        out["families"] = .array(ConvertConstants.familyLabels.map { .string($0) })
        out["mode"] = .string(model.mode)
        out["long_set"] = .bool(model.longSet)
        out["scan_modes"] = .array(ConvertConstants.scanModes.map { entry in
            var item = JSONObject()
            item["label"] = .string(entry.label)
            item["value"] = .string(entry.value)
            return .object(item)
        })
        out["orientation"] = .object(orientationJSON)
        out["orientation_ui"] = .object(orientationUI)
        out["order"] = .array(model.order.map { .string($0) })
        out["frame_keys"] = .array(model.frameKeys().map { .string($0) })
        out["frame_count"] = .int(model.frameCount())
        out["frame_groups"] = .array(frameGroups.map { group in
            .array(group.map { .string($0) })
        })
        out["files_by_key"] = .object(filesByKey)
        out["flat_key"] = model.flat.map { .string($0) } ?? .null
        out["dmin_key"] = model.dmin.map { .string($0) } ?? .null
        out["dmax_key"] = model.dmax.map { .string($0) } ?? .null
        out["flats"] = model.flatsValue().map { value in
            .array(value.map { .string($0) })
        } ?? .null
        out["flat_label"] = .string(model.flatLabel())
        out["frames"] = .array(tiles)
        out["tiles"] = .array(tiles)
        out["selected_key"] = selectedKey.map { .string($0) } ?? .null
        out["selected_frame"] = .intOrNull(model.frameNumber(selectedKey))
        out["nav_label"] = .string(navLabel)
        out["frame_label"] = .object(frameLabel)
        out["preview"] = preview
        out["sheet"] = .object(sheet)
        out["combos"] = combosSnapshot()
        out["checks"] = .object(checksRowsValue)
        out["combined_checks"] = .array(rawChecks)
        out["warning_keys"] = .array(ConvertText.sortedStrings(warningKeys).map { .string($0) })
        out["output"] = outputSnapshot()
        out["footer"] = .object(footer)
        out["start_enabled"] = .bool(startEnabled)
        out["can_start"] = .bool(startEnabled)
        out["primary_enabled"] = .bool(startEnabled)
        out["blockers"] = .array(reasons.map { .string($0) })
        out["loading_phase"] = phase.map { .string($0) } ?? .null
        out["settled"] = .bool(isSettled())
        out["check_error"] = checkError.map { .string($0) } ?? .null
        out["preflight_loading"] = .bool(preflightLoading)
        out["preflight"] = preflightData
        out["roll_checking"] = .bool(rollChecking)
        out["roll_problem"] = rollProblem.map { .string($0) } ?? .null
        out["exposure_pending"] = .bool(exposurePending)
        out["exposures_ready"] = .bool(exposuresReady())
        out["start_waiting"] = .bool(startWaiting)
        out["conflicts_pending"] = .bool(conflictsPending)
        out["conflict"] = conflictSnapshot() ?? .null
        out["last_message"] = lastMessage.map { .string($0) } ?? .null
        out["cancelled_banner"] = cancelBanner.map { .string($0) } ?? .null
        out["top_bar"] = .object(topBar)
        out["locked"] = .bool(locked)
        out["paused"] = .bool(paused)
        out["picture_bytes"] = .int(pictures.pictureBytes)
        out["pictures"] = .object(picturesJSON)
        return .object(out)
    }

    /// roll_sheet_pictures / roll_sheet_sources forwarded to the pictures seam.
    public func rollSheetPictures() -> JSONValue {
        pictures.setContext(pictureContext())
        return pictures.rollSheetPictures()
    }

    public func rollSheetSources() -> JSONValue {
        pictures.setContext(pictureContext())
        return pictures.rollSheetSources()
    }
}
