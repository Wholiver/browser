import AppKit
import Foundation
import UniformTypeIdentifiers

enum PasswordSpaceFilter: Hashable {
    case all
    case space(UUID)

    var containerID: UUID? {
        switch self {
        case .all:
            return nil
        case let .space(id):
            return id
        }
    }
}

@MainActor
enum PasswordCSVTransferHelper {
    static func importCSV(
        into containerID: UUID?,
        passwordManager: PasswordManagerService = .shared,
        completion: @escaping (Swift.Result<PasswordImportResult, Error>) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.title = L10n.string("Import Passwords from CSV")
        panel.prompt = L10n.string("Import")

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let rawText = try String(contentsOf: url, encoding: .utf8)
                let records = try PasswordCSVCodec.parse(rawText)
                let result = try passwordManager.importCredentials(records, into: containerID)
                completion(.success(result))
            } catch {
                completion(.failure(error))
            }
        }
    }

    static func exportCSV(
        for containerID: UUID?,
        passwordManager: PasswordManagerService = .shared,
        completion: @escaping (Swift.Result<URL, Error>) -> Void
    ) {
        Task {
            let authenticated = await passwordManager.authenticate(
                reason: L10n.string("Export your saved passwords to a CSV file")
            )
            guard authenticated else { return }

            await MainActor.run {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.commaSeparatedText]
                panel.nameFieldStringValue = "lino-passwords.csv"
                panel.title = L10n.string("Export Passwords to CSV")
                panel.prompt = L10n.string("Export")

                panel.begin { response in
                    guard response == .OK, let url = panel.url else { return }
                    do {
                        let csv = try passwordManager.exportCSV(for: containerID)
                        try csv.write(to: url, atomically: true, encoding: .utf8)
                        completion(.success(url))
                    } catch {
                        completion(.failure(error))
                    }
                }
            }
        }
    }
}

struct ImportedPasswordRecord: Equatable {
    let urlString: String
    let username: String
    let password: String
    let notes: String?
}

struct ExportedPasswordRecord: Equatable {
    let name: String
    let url: String
    let username: String
    let password: String
    let note: String
}

struct PasswordImportResult: Equatable {
    let addedCount: Int
    let updatedCount: Int
    let skippedCount: Int
}

enum PasswordCSVCodecError: LocalizedError, Equatable {
    case emptyFile
    case missingRequiredColumns

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The CSV file is empty."
        case .missingRequiredColumns:
            return "The CSV file must include URL and password columns (Chrome, Safari, Bitwarden, or 1Password format)."
        }
    }
}

enum PasswordCSVCodec {
    static func parse(_ csvText: String) throws -> [ImportedPasswordRecord] {
        let stripped = csvText.hasPrefix("\u{FEFF}") ? String(csvText.dropFirst()) : csvText
        let rows = parseRFC4180Rows(stripped)
            .filter { row in row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

        guard let headerRow = rows.first else {
            throw PasswordCSVCodecError.emptyFile
        }

        let normalizedHeaders = headerRow.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "_")
                .replacingOccurrences(of: "-", with: "_")
        }

        let urlIndex = firstMatchingIndex(in: normalizedHeaders, candidates: [
            "url", "login_uri", "website", "origin", "site", "hostname", "host", "uri"
        ])
        let usernameIndex = firstMatchingIndex(in: normalizedHeaders, candidates: [
            "username", "login_username", "user", "login", "email", "account"
        ])
        let passwordIndex = firstMatchingIndex(in: normalizedHeaders, candidates: [
            "password", "login_password", "pass", "pwd"
        ])
        let notesIndex = firstMatchingIndex(in: normalizedHeaders, candidates: [
            "note", "notes", "comment", "comments"
        ])
        let typeIndex = firstMatchingIndex(in: normalizedHeaders, candidates: ["type"])

        guard let urlIndex, let passwordIndex else {
            throw PasswordCSVCodecError.missingRequiredColumns
        }

        var records: [ImportedPasswordRecord] = []
        records.reserveCapacity(max(0, rows.count - 1))

        for row in rows.dropFirst() {
            if let typeIndex, typeIndex < row.count {
                let rowType = row[typeIndex].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !rowType.isEmpty && rowType != "login" {
                    continue
                }
            }

            let rawURL = urlIndex < row.count ? row[urlIndex].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let username = (usernameIndex.flatMap { $0 < row.count ? row[$0] : nil } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let password = passwordIndex < row.count ? row[passwordIndex] : ""
            let rawNotes = notesIndex.flatMap { $0 < row.count ? row[$0] : nil }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = (rawNotes?.isEmpty == false) ? rawNotes : nil

            records.append(
                ImportedPasswordRecord(
                    urlString: rawURL,
                    username: username,
                    password: password,
                    notes: notes
                )
            )
        }

        return records
    }

    static func serialize(_ records: [ExportedPasswordRecord]) -> String {
        var lines: [String] = ["name,url,username,password,note"]
        lines.reserveCapacity(records.count + 1)

        for record in records {
            let fields = [
                escapeField(record.name),
                escapeField(record.url),
                escapeField(record.username),
                escapeField(record.password),
                escapeField(record.note)
            ]
            lines.append(fields.joined(separator: ","))
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func firstMatchingIndex(in headers: [String], candidates: [String]) -> Int? {
        for candidate in candidates {
            if let index = headers.firstIndex(of: candidate) {
                return index
            }
        }
        return nil
    }

    private static func escapeField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return value
    }

    private static func parseRFC4180Rows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let ch = characters[index]

            if inQuotes {
                if ch == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        currentField.append("\"")
                        index += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r" {
                    currentRow.append(currentField)
                    currentField = ""
                    rows.append(currentRow)
                    currentRow = []
                    if index + 1 < characters.count, characters[index + 1] == "\n" {
                        index += 1
                    }
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    rows.append(currentRow)
                    currentRow = []
                } else {
                    currentField.append(ch)
                }
            }

            index += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }

        return rows
    }
}
