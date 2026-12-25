import Foundation

/// Roll-level helpers forwarded to the Library, IsRoll and
/// PathUtil modules: frames, is_roll, roll_film_family, roll_json_path and
/// thumb_cache_dir.
public enum CalibrationFiles {
    /// <folder>.json, else the only anchor record,
    /// else with several anchor records the frame's own record named in its
    /// EXR header, else the only *.json.
    public static func rollJsonPath(_ folder: String, frame: String? = nil) -> String? {
        Library.rollJSONPath(folder, frame: frame)
    }

    /// Roll film family: a roll folder or a frame path inside it.
    public static func rollFilmFamily(path: String) -> String {
        Library.rollFilmFamily(path: path)
    }

    // MARK: - Frames and rolls

    /// Sorted *.exr without plain.exr and the roll
    /// JSON's D-min frame.
    public static func frames(_ roll: String) -> [String] {
        CalibrationRoll.frames(roll)
    }

    public static func isRoll(_ folder: String) -> Bool {
        CalibrationRoll.isRoll(folder)
    }

    /// The app's own preview cache folder.
    public static func thumbCacheDir(
        _ roll: String, home: String = Paths.homeDirectory()
    ) -> String {
        let path = PyPath.expandUser(
            PyPath.posixPathString(roll), home: home)
        let text = CalibrationRollPath.resolve(path, home: home)
        let digest = String(sha1Hex(Array(text.utf8)).prefix(12))
        let name = PyFile.name(path)
        let root = PyPath.join(
            root: home, "Library", "Caches", "Film Scan", "previews")
        let entry = "\((name.isEmpty ? "roll" : name))-\(digest)"
        return PyPath.join(root, entry)
    }

    private static func sha1Hex(_ input: [UInt8]) -> String {
        var message = input
        let bitLength = UInt64(input.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        var h0: UInt32 = 0x67452301
        var h1: UInt32 = 0xEFCDAB89
        var h2: UInt32 = 0x98BADCFE
        var h3: UInt32 = 0x10325476
        var h4: UInt32 = 0xC3D2E1F0
        func rotateLeft(_ value: UInt32, _ count: UInt32) -> UInt32 {
            (value << count) | (value >> (32 - count))
        }
        var offset = 0
        while offset < message.count {
            var words = [UInt32](repeating: 0, count: 80)
            for index in 0..<16 {
                let base = offset + index * 4
                words[index] = (UInt32(message[base]) << 24)
                    | (UInt32(message[base + 1]) << 16)
                    | (UInt32(message[base + 2]) << 8)
                    | UInt32(message[base + 3])
            }
            for index in 16..<80 {
                let value = words[index - 3] ^ words[index - 8]
                    ^ words[index - 14] ^ words[index - 16]
                words[index] = rotateLeft(value, 1)
            }
            var a = h0, b = h1, c = h2, d = h3, e = h4
            for index in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch index {
                case 0..<20:
                    f = (b & c) | ((~b) & d)
                    k = 0x5A827999
                case 20..<40:
                    f = b ^ c ^ d
                    k = 0x6ED9EBA1
                case 40..<60:
                    f = (b & c) | (b & d) | (c & d)
                    k = 0x8F1BBCDC
                default:
                    f = b ^ c ^ d
                    k = 0xCA62C1D6
                }
                let temp = rotateLeft(a, 5) &+ f &+ e &+ k &+ words[index]
                e = d
                d = c
                c = rotateLeft(b, 30)
                b = a
                a = temp
            }
            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            offset += 64
        }
        let words = [h0, h1, h2, h3, h4]
        let hex = "0123456789abcdef"
        let digits = Array(hex.utf8)
        var out = [UInt8]()
        out.reserveCapacity(40)
        for word in words {
            for shift in stride(from: 28, through: 0, by: -4) {
                out.append(digits[Int((word >> UInt32(shift)) & 0xf)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
