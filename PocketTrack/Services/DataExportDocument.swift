//
//  DataExportDocument.swift
//  PocketTrack
//

import SwiftUI
import UniformTypeIdentifiers

/// Native `FileDocument` wrapper for exporting JSON backups and CSV files to Files.
struct DataExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
