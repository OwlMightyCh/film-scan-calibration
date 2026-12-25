import Foundation

/// Settings, ping and log ops.
public enum Ops {
    public static func register(_ ctx: Context) {
        ctx.register("settings.get", onLoop: true, errorName: "settings_get") { _ in
            .object(ctx.settings.toDict())
        }
        ctx.register("settings.set", params: ["values"], onLoop: true,
                     errorName: "settings_set") { args in
            let values = try args.required("values")
            guard case .object(let object) = values else {
                throw ServiceError.value("settings.set values must be an object")
            }
            let settings = ctx.settings
            var merged = settings.toDict()
            for (key, value) in object.pairs where merged[key] != nil {
                merged[key] = value
            }
            try Settings.writeAtomic(.object(merged), to: settings.path)
            settings.load()
            try settings.save()
            for name in ["convert", "calibrate"] {
                ctx.flow(name)?.refreshSettings()
            }
            ctx.publishAll()
            return .object(settings.toDict())
        }
        ctx.register("settings.clear_history", onLoop: true,
                     errorName: "settings_clear_history") { _ in
            try ctx.settings.clearHistory()
            ctx.publishAll()
            return .object(ctx.settings.toDict())
        }
        ctx.register("ping", onLoop: true, errorName: "ping") { _ in
            .string("pong")
        }
        ctx.register("log.write", params: ["text"], onLoop: true,
                     errorName: "log_write") { args in
            let value = try args.required("text")
            ServiceLog.write(pythonString(value))
            return .null
        }
    }
}
