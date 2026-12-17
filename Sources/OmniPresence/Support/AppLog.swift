import os

/// Unified-log categories. Read with:
/// log stream --predicate 'subsystem == "com.omnipresence.mac"' --level debug
enum AppLog {
    static let ui = Logger(subsystem: "com.omnipresence.mac", category: "ui")
    static let capture = Logger(subsystem: "com.omnipresence.mac", category: "capture")
}
