import Foundation

/// Reads and writes password CSV files: the exports of Chrome, Safari and Apple's Passwords app,
/// Firefox, Bitwarden and 1Password. Columns are found by their header, in any order, so any of
/// those files (and most others) import as they are. Export writes Chrome's columns.
enum PasswordCSV {
    struct Row: Equatable {
        var name = ""
        var url = ""
        var username = ""
        var password = ""
        var note = ""
    }

    enum ParseError: Error, Equatable {
        case empty
        /// No column for the address or the password.
        case missingColumns

        var message: String {
            switch self {
            case .empty: return "The file is empty."
            case .missingColumns: return "This doesn’t look like a passwords file: it needs columns for the website and the password."
            }
        }
    }

    /// Header names per field, lowercased with spaces, dashes and underscores removed.
    static let urlHeaders = ["url", "website", "websiteaddress", "loginuri", "loginurl", "uri", "origin", "hostname", "site", "webaddress"]
    static let usernameHeaders = ["username", "loginusername", "login", "user", "email", "loginname", "emailaddress", "userid"]
    static let passwordHeaders = ["password", "loginpassword", "pass"]
    static let nameHeaders = ["name", "title"]
    static let noteHeaders = ["note", "notes", "comment", "comments", "extra"]

    private static func normalize(_ header: String) -> String {
        header.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The rows of a passwords file. Rows without an address or a password are left out, as are
    /// Bitwarden rows that aren't logins (secure notes, cards).
    static func parse(_ text: String) -> Result<[Row], ParseError> {
        let records = self.records(text).filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard let header = records.first else { return .failure(.empty) }
        let keys = header.map(normalize)
        func column(_ names: [String]) -> Int? {
            for name in names { if let i = keys.firstIndex(of: name) { return i } }
            return nil
        }
        guard let urlColumn = column(urlHeaders), let passwordColumn = column(passwordHeaders) else {
            return .failure(.missingColumns)
        }
        let usernameColumn = column(usernameHeaders)
        let nameColumn = column(nameHeaders)
        let noteColumn = column(noteHeaders)
        let typeColumn = keys.firstIndex(of: "type")
        var rows: [Row] = []
        for record in records.dropFirst() {
            func value(_ i: Int?) -> String { i.flatMap { $0 < record.count ? record[$0] : nil } ?? "" }
            if let typeColumn, !value(typeColumn).isEmpty, value(typeColumn).lowercased() != "login" { continue }
            let row = Row(name: value(nameColumn), url: value(urlColumn).trimmingCharacters(in: .whitespaces),
                          username: value(usernameColumn), password: value(passwordColumn), note: value(noteColumn))
            if row.url.isEmpty || row.password.isEmpty { continue }
            rows.append(row)
        }
        return .success(rows)
    }

    /// The origin a row's address belongs to. Bare hosts (`example.com`) are taken as HTTPS;
    /// app links (`android://…`) and anything else that isn't a web page give nil.
    static func origin(of url: String) -> LoginOrigin? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") { return LoginOrigin(trimmed) }
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        return LoginOrigin("https://" + trimmed)
    }

    /// RFC 4180 records: quoted fields may hold commas, line breaks and doubled quotes. A byte
    /// order mark and Windows line endings are fine.
    static func records(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var chars = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar? = nil
        var first = true
        while let c = pending ?? chars.next() {
            pending = nil
            if first { first = false; if c == "\u{FEFF}" { continue } }
            if quoted {
                if c == "\"" {
                    if let next = chars.next() {
                        if next == "\"" { field.unicodeScalars.append("\"") } else { quoted = false; pending = next }
                    } else {
                        quoted = false
                    }
                } else {
                    field.unicodeScalars.append(c)
                }
                continue
            }
            switch c {
            case "\"" where field.isEmpty: quoted = true
            case ",": record.append(field); field = ""
            case "\r":
                // \r\n or a lone \r ends the record.
                if let next = chars.next(), next != "\n" { pending = next }
                record.append(field); field = ""
                records.append(record); record = []
            case "\n":
                record.append(field); field = ""
                records.append(record); record = []
            default: field.unicodeScalars.append(c)
            }
        }
        if !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        return records
    }

    /// Chrome's export columns: `name,url,username,password,note`. Not encrypted.
    static func export(_ rows: [Row]) -> String {
        var out = "name,url,username,password,note\r\n"
        for row in rows {
            out += [row.name, row.url, row.username, row.password, row.note].map(escape).joined(separator: ",") + "\r\n"
        }
        return out
    }

    static func escape(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) || value.hasPrefix(" ") || value.hasSuffix(" ") else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
