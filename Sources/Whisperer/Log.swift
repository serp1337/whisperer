import Foundation
import os

/// `log stream --predicate 'subsystem == "com.serp1337.whisperer"'` to watch it live,
/// `log show --predicate '...' --last 10m` after the fact.
enum Log {
    static let app = Logger(subsystem: "com.serp1337.whisperer", category: "app")
    static let hotkey = Logger(subsystem: "com.serp1337.whisperer", category: "hotkey")
    static let audio = Logger(subsystem: "com.serp1337.whisperer", category: "audio")
    static let api = Logger(subsystem: "com.serp1337.whisperer", category: "api")
}
