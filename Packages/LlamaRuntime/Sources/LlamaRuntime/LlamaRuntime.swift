@_exported import llama
import Foundation

public enum LlamaRuntimeMetadata {
    public static let pinnedTag = "b13132"
    public static let pinnedCommit = "756aea708a097e27c1aa437c4f1a2059c592ab8a"

    public static var libraryVersion: String {
        String(cString: llama_version())
    }

    public static var systemInfo: String {
        String(cString: llama_print_system_info())
    }
}
