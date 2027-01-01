//
//  WebPageTextExtractor.swift
//  Reynard
//

import Foundation

/// Fetches a page URL and extracts its readable text so the "Open in Baidu
/// Translate" action can send the whole page to Baidu's text translation page.
/// Baidu removed its old `transpage` webpage translator; its current mobile
/// translation result page renders text passed through the `query` parameter.
enum WebPageTextExtractor {
    static let maximumLength = 3500

    static func extract(from url: URL) async -> String {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return ""
        }

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 15_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.3 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "zh-CN,zh;q=0.9,en;q=0.8",
            forHTTPHeaderField: "Accept-Language"
        )

        do {
            let (data, response) = try await fetch(request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= 4 * 1024 * 1024 else {
                return ""
            }
            let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? ""
            guard !html.isEmpty else {
                return ""
            }
            return extractText(fromHTML: html, maximumLength: maximumLength)
        } catch {
            return ""
        }
    }

    static func extractText(fromHTML html: String, maximumLength: Int) -> String {
        let title = firstMatch(
            in: html,
            pattern: "<title[^>]*>([\\s\\S]*?)</title>"
        ).map(decodeEntities)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var cleaned = html
        cleaned = replacingMatches(in: cleaned, pattern: "<!--[\\s\\S]*?-->", with: " ")
        cleaned = replacingMatches(
            in: cleaned,
            pattern: "<(script|style|noscript|svg|template|head)[^>]*>[\\s\\S]*?</\\1>",
            with: " ",
            options: [.caseInsensitive]
        )
        cleaned = replacingMatches(
            in: cleaned,
            pattern: "<br\\s*/?>",
            with: "\n",
            options: [.caseInsensitive]
        )
        cleaned = replacingMatches(
            in: cleaned,
            pattern: "</?(p|div|li|h[1-6]|tr|td|th|section|article|header|footer|main|nav|aside|blockquote|pre|table|ul|ol|dl|dt|dd|form|fieldset|figure|figcaption)[^>]*>",
            with: "\n",
            options: [.caseInsensitive]
        )
        cleaned = replacingMatches(in: cleaned, pattern: "<[^>]+>", with: " ")
        cleaned = decodeEntities(cleaned)

        var lines: [String] = []
        var seen = Set<String>()
        var total = 0

        func appendLine(_ raw: String) {
            let line = raw
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !seen.contains(line) else {
                return
            }
            seen.insert(line)
            if total >= maximumLength {
                return
            }
            let remaining = maximumLength - total
            let piece = line.count > remaining ? String(line.prefix(remaining)) : line
            lines.append(piece)
            total += piece.count + 1
        }

        appendLine(title)
        for line in cleaned.components(separatedBy: .newlines) {
            appendLine(line)
            if total >= maximumLength {
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if #available(iOS 15.0, *) {
            return try await URLSession.shared.data(for: request)
        }
        return try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let data = data, let response = response {
                    continuation.resume(returning: (data, response))
                } else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                }
            }.resume()
        }
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let resultRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[resultRange])
    }

    private static func replacingMatches(
        in text: String,
        pattern: String,
        with replacement: String,
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: replacement
        )
    }

    private static func decodeEntities(_ text: String) -> String {
        var result = text
        let named: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&middot;", "·"),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&hellip;", "…"),
            ("&copy;", "©"),
            ("&reg;", "®"),
            ("&trade;", "™"),
            ("&laquo;", "«"),
            ("&raquo;", "»"),
        ]
        for (entity, replacement) in named {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        result = replacingNumericEntities(in: result, pattern: "&#(\\d+);", radix: 10)
        result = replacingNumericEntities(in: result, pattern: "&#x([0-9a-fA-F]+);", radix: 16)
        return result
    }

    private static func replacingNumericEntities(
        in text: String,
        pattern: String,
        radix: Int
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let matches = regex.matches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text)
        )
        guard !matches.isEmpty else {
            return text
        }
        var output = text
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let fullRange = Range(match.range(at: 0), in: output),
                  let numberRange = Range(match.range(at: 1), in: output),
                  let value = Int(output[numberRange], radix: radix),
                  let scalar = UnicodeScalar(value) else {
                continue
            }
            output.replaceSubrange(fullRange, with: String(Character(scalar)))
        }
        return output
    }
}
