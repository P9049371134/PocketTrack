//
//  GGUFInspector.swift
//  PocketTrack
//
//  Validates GGUF binary headers with checked integer conversions and architecture
//  allowlisting before reading full tensor graphs, extracting full-attention and
//  Gated DeltaNet recurrent metadata for memory planning.
//

import Foundation
import LlamaRuntime

nonisolated struct GGUFMetadataReport: Equatable, Sendable {
    let fileName: String
    let fileSizeBytes: Int64
    let formatVersion: UInt32
    let tensorCount: Int
    let architecture: String
    let modelName: String?
    let fileTypeName: String
    let layerCount: Int
    let contextTrainLength: Int
    let hasChatTemplate: Bool
    let architectureSpec: AIModelArchitectureSpec
}

nonisolated enum GGUFInspectionError: LocalizedError, Equatable, Sendable {
    case fileDoesNotExist
    case notRegularFile
    case fileTooSmall
    case fileTooLarge(Int64)
    case invalidMagicHeader
    case unsupportedGGUFVersion(UInt32)
    case corruptedMetadata
    case metadataIntegerOverflow
    case missingTensors
    case excessiveTensorCount(Int)
    case unsupportedArchitecture(String)

    var errorDescription: String? {
        switch self {
        case .fileDoesNotExist:
            return "The selected GGUF file could not be found."
        case .notRegularFile:
            return "The selected path is not a readable GGUF model file."
        case .fileTooSmall:
            return "The selected file is too small to be a valid GGUF language model."
        case .fileTooLarge:
            return "The selected GGUF file exceeds PocketTrack's maximum local model limit (12 GB)."
        case .invalidMagicHeader:
            return "The selected file does not have a valid GGUF header (missing 'GGUF' magic bytes)."
        case .unsupportedGGUFVersion(let version):
            return "Unsupported GGUF container version (\(version))."
        case .corruptedMetadata:
            return "Could not parse GGUF metadata cleanly; the file may be truncated or corrupted."
        case .metadataIntegerOverflow:
            return "The GGUF file contains out-of-range integer metadata and was rejected."
        case .missingTensors:
            return "The GGUF file contains zero tensor weights and cannot run inference."
        case .excessiveTensorCount(let count):
            return "The GGUF file declares an unsupported tensor count (\(count))."
        case .unsupportedArchitecture(let arch):
            return "Model architecture '\(arch)' is not on PocketTrack's supported text-generation allowlist."
        }
    }
}

nonisolated enum GGUFInspector {
    /// Minimum valid quantized LLM weight threshold (~50 MB avoids accidental text/JSON files renamed `.gguf`).
    static let minimumModelSizeBytes: Int64 = 50 * 1024 * 1024
    /// Maximum supported local model file size (12 GB prevents corrupted sparse files or unsupported massive blobs).
    static let maximumModelSizeBytes: Int64 = 12 * 1024 * 1024 * 1024
    static let maximumTensorCount: Int = 16_384
    static let maximumLayerCount: Int = 256
    static let maximumContextTrainLength: Int = 2_097_152

    /// Explicit allowlist of offline text/tool-calling architectures verified compatible with PocketTrack's chat/runtime pipeline.
    static let supportedArchitectures: Set<String> = [
        "qwen35", "qwen3_5", "qwen3", "qwen2",
        "llama", "gemma2", "gemma3", "phi3", "mistral"
    ]

    static func inspect(fileAt url: URL, enforceMinimumSize: Bool = true) throws -> GGUFMetadataReport {
        let resolvedURL = url.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            throw GGUFInspectionError.fileDoesNotExist
        }

        let values = try resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile ?? false else {
            throw GGUFInspectionError.notRegularFile
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        guard let byteSize = (attributes[.size] as? NSNumber)?.int64Value, byteSize >= 24 else {
            throw GGUFInspectionError.fileTooSmall
        }
        if enforceMinimumSize && byteSize < minimumModelSizeBytes {
            throw GGUFInspectionError.fileTooSmall
        }
        if byteSize > maximumModelSizeBytes {
            throw GGUFInspectionError.fileTooLarge(byteSize)
        }

        let handle = try FileHandle(forReadingFrom: resolvedURL)
        defer { try? handle.close() }
        let headerData = try handle.read(upToCount: 24) ?? Data()
        guard headerData.count == 24 else {
            throw GGUFInspectionError.fileTooSmall
        }
        guard headerData.prefix(4) == Data("GGUF".utf8) else {
            throw GGUFInspectionError.invalidMagicHeader
        }
        let version = headerData.subdata(in: 4..<8).withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self).littleEndian
        }
        guard version >= 2 && version <= 3 else {
            throw GGUFInspectionError.unsupportedGGUFVersion(version)
        }

        let headerTensorCountU64 = headerData.subdata(in: 8..<16).withUnsafeBytes {
            $0.loadUnaligned(as: UInt64.self).littleEndian
        }
        let headerKVCountU64 = headerData.subdata(in: 16..<24).withUnsafeBytes {
            $0.loadUnaligned(as: UInt64.self).littleEndian
        }
        guard let headerTensorCount = Int(exactly: headerTensorCountU64),
              headerTensorCount > 0,
              let headerKVCount = Int(exactly: headerKVCountU64),
              headerKVCount >= 0 && headerKVCount <= 65_536 else {
            throw GGUFInspectionError.metadataIntegerOverflow
        }
        guard headerTensorCount <= maximumTensorCount else {
            throw GGUFInspectionError.excessiveTensorCount(headerTensorCount)
        }

        let params = gguf_init_params(no_alloc: true, ctx: nil)
        guard let ggufCtx = resolvedURL.path.withCString({ cPath in
            gguf_init_from_file(cPath, params)
        }) else {
            throw GGUFInspectionError.corruptedMetadata
        }
        defer { gguf_free(ggufCtx) }

        let parsedTensors = gguf_get_n_tensors(ggufCtx)
        guard parsedTensors > 0, let tensorCount = Int(exactly: parsedTensors), tensorCount <= maximumTensorCount else {
            throw GGUFInspectionError.missingTensors
        }

        let arch = (stringValue(in: ggufCtx, key: "general.architecture") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !arch.isEmpty, supportedArchitectures.contains(arch.lowercased()) else {
            throw GGUFInspectionError.unsupportedArchitecture(arch.isEmpty ? "unknown" : arch)
        }

        let name = stringValue(in: ggufCtx, key: "general.name")
        let ftypeRaw = try checkedIntValue(in: ggufCtx, key: "general.file_type")
        let ftypeSummary: String
        if let ftypeRaw,
           let u32Ftype = UInt32(exactly: ftypeRaw),
           let cStr = llama_ftype_name(llama_ftype(rawValue: u32Ftype)) {
            ftypeSummary = String(cString: cStr)
        } else {
            ftypeSummary = "Quantized GGUF"
        }

        guard let layers = try checkedIntValue(in: ggufCtx, key: "\(arch).block_count"),
              layers >= 1,
              layers <= maximumLayerCount else {
            throw GGUFInspectionError.corruptedMetadata
        }

        let rawCtxTrain = try checkedIntValue(in: ggufCtx, key: "\(arch).context_length") ?? 4096
        guard rawCtxTrain >= 512, rawCtxTrain <= maximumContextTrainLength else {
            throw GGUFInspectionError.metadataIntegerOverflow
        }

        let fullAttentionInterval = try checkedIntValue(in: ggufCtx, key: "\(arch).full_attention_interval")
        let headCountKV = try checkedIntValue(in: ggufCtx, key: "\(arch).attention.head_count_kv")
        let keyLength = try checkedIntValue(in: ggufCtx, key: "\(arch).attention.key_length")
        let valueLength = try checkedIntValue(in: ggufCtx, key: "\(arch).attention.value_length")
        let ssmInner = try checkedIntValue(in: ggufCtx, key: "\(arch).ssm.inner_size")
        let ssmState = try checkedIntValue(in: ggufCtx, key: "\(arch).ssm.state_size")
        let ssmConv = try checkedIntValue(in: ggufCtx, key: "\(arch).ssm.conv_kernel")
        let hasTemplate = stringValue(in: ggufCtx, key: "tokenizer.chat_template") != nil

        let spec = AIModelArchitectureSpec.estimate(
            architecture: arch,
            layerCount: layers,
            fullAttentionInterval: fullAttentionInterval,
            headCountKV: headCountKV,
            keyDim: keyLength,
            valueDim: valueLength,
            ssmInnerSize: ssmInner,
            ssmStateSize: ssmState,
            ssmConvKernel: ssmConv
        )

        return GGUFMetadataReport(
            fileName: url.lastPathComponent,
            fileSizeBytes: byteSize,
            formatVersion: version,
            tensorCount: tensorCount,
            architecture: arch,
            modelName: name,
            fileTypeName: ftypeSummary,
            layerCount: layers,
            contextTrainLength: rawCtxTrain,
            hasChatTemplate: hasTemplate,
            architectureSpec: spec
        )
    }

    private static func stringValue(in ctx: OpaquePointer, key: String) -> String? {
        let keyID = key.withCString { gguf_find_key(ctx, $0) }
        guard keyID >= 0, gguf_get_kv_type(ctx, keyID) == GGUF_TYPE_STRING else { return nil }
        guard let cStr = gguf_get_val_str(ctx, keyID) else { return nil }
        return String(cString: cStr)
    }

    private static func checkedIntValue(in ctx: OpaquePointer, key: String) throws -> Int? {
        let keyID = key.withCString { gguf_find_key(ctx, $0) }
        guard keyID >= 0 else { return nil }
        switch gguf_get_kv_type(ctx, keyID) {
        case GGUF_TYPE_UINT32:
            return Int(gguf_get_val_u32(ctx, keyID))
        case GGUF_TYPE_INT32:
            return Int(gguf_get_val_i32(ctx, keyID))
        case GGUF_TYPE_UINT64:
            let val = gguf_get_val_u64(ctx, keyID)
            guard let exact = Int(exactly: val) else {
                throw GGUFInspectionError.metadataIntegerOverflow
            }
            return exact
        case GGUF_TYPE_INT64:
            let val = gguf_get_val_i64(ctx, keyID)
            guard let exact = Int(exactly: val) else {
                throw GGUFInspectionError.metadataIntegerOverflow
            }
            return exact
        default:
            return nil
        }
    }
}
