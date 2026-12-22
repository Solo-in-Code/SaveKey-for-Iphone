// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Comma-separated values, as password managers write them (RFC 4180).
enum CSV {
    /// The rows of `text`, without the empty ones. The separator is a comma, or a semicolon when the
    /// first line has no comma. Works on bytes: Swift treats "\r\n" as one character.
    static func parse(_ text: String) -> [[String]] {
        let bytes = [UInt8](text.utf8)
        let quote = UInt8(ascii: "\""), cr = UInt8(ascii: "\r"), lf = UInt8(ascii: "\n")
        let comma = UInt8(ascii: ","), semicolon = UInt8(ascii: ";")
        let firstLine = bytes.prefix { $0 != lf && $0 != cr }
        let separator = !firstLine.contains(comma) && firstLine.contains(semicolon) ? semicolon : comma

        var rows: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var quoted = false
        var fieldStarted = false
        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            fieldStarted = false
        }
        func endRow() {
            endField()
            if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
            row = []
        }
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if quoted {
                if c != quote {
                    field.append(c)
                } else if i + 1 < bytes.count, bytes[i + 1] == quote {
                    field.append(quote)
                    i += 1
                } else {
                    quoted = false
                }
            } else if c == quote, !fieldStarted {
                // Only at the start of a field: a quote inside an unquoted password is just a character.
                quoted = true
                fieldStarted = true
            } else if c == separator {
                endField()
            } else if c == lf || c == cr {
                if c == cr, i + 1 < bytes.count, bytes[i + 1] == lf { i += 1 }
                endRow()
            } else {
                field.append(c)
                fieldStarted = true
            }
            i += 1
        }
        endRow()
        return rows
    }

    static func write(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { value in
                let needsQuotes = value.utf8.contains { $0 == 0x2C || $0 == 0x22 || $0 == 0x0A || $0 == 0x0D }
                    || value.first == " " || value.last == " "
                return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
            }.joined(separator: ",") + "\r\n"
        }.joined()
    }
}
