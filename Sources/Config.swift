import Foundation

struct Rule: Codable, Equatable {
    var bundleID: String
    /// "web"  = crop to the web page area (browsers)
    /// "top"  = cut points off the top: `top` if set, else the detected title bar + toolbar height
    /// "none" = whole window
    var crop: String
    /// Points to cut off the top for crop == "top"; also the fallback for "web" if no page area is found.
    var top: Double?
}

struct Config: Codable {
    var rules: [Rule]
    var fitWindows: Bool
    var fps: Int
    /// Display to present on (CGDirectDisplayID), picked in the menu. nil / not connected = first external.
    var display: UInt32?
    /// Preview of the output on the laptop screen. nil = on.
    var mirror: Bool?
}

let defaultConfig = Config(
    rules: [
        Rule(bundleID: "com.apple.Safari", crop: "web", top: nil),
        Rule(bundleID: "com.google.Chrome", crop: "web", top: nil),
        Rule(bundleID: "com.microsoft.Powerpoint", crop: "none", top: nil),
        Rule(bundleID: "com.apple.iWork.Keynote", crop: "none", top: nil),
        Rule(bundleID: "com.apple.Preview", crop: "none", top: nil),
    ],
    fitWindows: true,
    fps: 60
)

let configURL: URL = {
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Presenter", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("config.json")
}()

func saveConfig(_ cfg: Config) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(cfg) { try? data.write(to: configURL) }
}

func loadConfig() -> Config {
    if let data = try? Data(contentsOf: configURL) {
        if let cfg = try? JSONDecoder().decode(Config.self, from: data) { return cfg }
        NSLog("Presenter: config.json is invalid, using defaults")
        return defaultConfig
    }
    saveConfig(defaultConfig)
    return defaultConfig
}
