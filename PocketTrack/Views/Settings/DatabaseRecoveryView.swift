//
//  DatabaseRecoveryView.swift
//  PocketTrack
//
//  Non-destructive recovery screen shown if SwiftData fails to initialize at launch.
//  Preserves the user's original database and attachment files, permits retries,
//  and offers sanitized diagnostic log export.
//

import SwiftUI
import UniformTypeIdentifiers

struct DatabaseRecoveryView: View {
    let bootstrapController: PersistenceBootstrapController
    let report: StoreDiagnosticReport

    @State private var exportDocument: DataExportDocument?
    @State private var isExportingDiagnostics = false
    @State private var retryStatusMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SummaryCardView {
                        VStack(spacing: 12) {
                            Image(systemName: "externaldrive.badge.exclamationmark")
                                .font(.system(size: 40, weight: .semibold))
                                .foregroundStyle(AppTheme.warning)

                            Text("Database Could Not Be Opened")
                                .font(.title3.weight(.bold))
                                .multilineTextAlignment(.center)

                            Text("PocketTrack was unable to open your local database on this launch. Your existing financial records and receipt photos have not been deleted or overwritten.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }

                    SummaryCardView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Diagnostics Summary")
                                .font(AppTheme.Typography.cardTitle)
                                .foregroundStyle(.secondary)

                            LabeledContent("Store File on Disk", value: report.storeExistsOnDisk ? "Preserved" : "Not Found")
                            LabeledContent("Attachments Folder", value: report.attachmentsDirectoryExists ? "Preserved" : "Not Found")
                            LabeledContent("Error Domain", value: report.errorDomain)
                            LabeledContent("Error Code", value: "\(report.errorCode)")
                        }
                        .font(.subheadline)
                    }

                    if let retryStatusMessage {
                        InlineNoticeView(message: retryStatusMessage, tone: .warning)
                    }

                    VStack(spacing: 10) {
                        Button {
                            let ok = bootstrapController.retryInitialization()
                            if !ok {
                                retryStatusMessage = "Reopening still failed. Try freeing device storage or restarting your iPhone before retrying."
                            }
                        } label: {
                            Label("Retry Opening Database", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.brandEmerald)
                        .disabled(bootstrapController.isRetrying)

                        Button {
                            let reportText = report.formattedTextReport()
                            if let data = reportText.data(using: .utf8) {
                                exportDocument = DataExportDocument(data: data)
                                isExportingDiagnostics = true
                            }
                        } label: {
                            Label("Export Diagnostics Report", systemImage: "doc.text")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(16)
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("Storage Recovery")
            .navigationBarTitleDisplayMode(.inline)
            .fileExporter(
                isPresented: $isExportingDiagnostics,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "PocketTrack-Startup-Diagnostics.txt"
            ) { _ in
                exportDocument = nil
            }
        }
    }
}
