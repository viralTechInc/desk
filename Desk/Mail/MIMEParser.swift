import Foundation

/// Turns a Gmail `format=full` payload into readable text and HTML, decodes RFC 2047 header
/// words, and reduces HTML to plain text for search and previews.
enum MIMEParser {
    /// Collects every text/plain and text/html part (multipart/alternative gives both of the
    /// same content; the reader prefers HTML) and lists the attachments by name.
    static func body(from payload: GmailPart?) -> MailBody {
        var texts: [String] = []
        var htmls: [String] = []
        var attachments: [MailAttachment] = []
        walk(payload) { part in
            let mime = (part.mimeType ?? "application/octet-stream").lowercased()
            let filename = part.filename ?? ""
            let isText = mime == "text/plain" || mime == "text/html"
            if !filename.isEmpty || (part.body?.attachmentId != nil && !isText) {
                attachments.append(MailAttachment(filename: filename.isEmpty ? "Attachment" : filename,
                                                  mimeType: mime, size: part.body?.size ?? 0))
                return
            }
            guard isText, let data = part.body?.data, let bytes = Data(base64URLEncoded: data) else { return }
            let string = decode(bytes, charset: parameter("charset", of: header("Content-Type", in: part)))
            if mime == "text/plain" { texts.append(string) } else { htmls.append(string) }
        }
        return MailBody(text: texts.isEmpty ? nil : texts.joined(separator: "\n\n"),
                        html: htmls.isEmpty ? nil : htmls.joined(separator: "\n<hr>\n"),
                        attachments: attachments)
    }

    private static func walk(_ part: GmailPart?, _ visit: (GmailPart) -> Void) {
        guard let part else { return }
        if let parts = part.parts, !parts.isEmpty {
            for child in parts { walk(child, visit) }
        } else {
            visit(part)
        }
    }

    static func header(_ name: String, in part: GmailPart?) -> String? {
        part?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// `charset` out of `text/html; charset="UTF-8"`.
    static func parameter(_ name: String, of headerValue: String?) -> String? {
        guard let headerValue else { return nil }
        for piece in headerValue.split(separator: ";").dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, kv[0].caseInsensitiveCompare(name) == .orderedSame else { continue }
            return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return nil
    }

    static func decode(_ data: Data, charset: String?) -> String {
        if let encoding = encoding(named: charset), let s = String(data: data, encoding: encoding) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    static func encoding(named name: String?) -> String.Encoding? {
        guard let name = name?.lowercased().trimmingCharacters(in: .whitespaces), !name.isEmpty else { return .utf8 }
        switch name {
        case "utf-8", "utf8": return .utf8
        case "us-ascii", "ascii": return .ascii
        case "iso-8859-1", "latin1", "iso8859-1": return .isoLatin1
        case "iso-8859-2": return .isoLatin2
        case "windows-1252", "cp1252": return .windowsCP1252
        case "windows-1251", "cp1251": return .windowsCP1251
        case "utf-16", "utf16": return .utf16
        default:
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cf != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
    }

    // MARK: RFC 2047 encoded words

    private static let encodedWord = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([bBqQ])\?([^?\s]*)\?="#)
    private static let betweenWords = try! NSRegularExpression(pattern: #"(\?=)\s+(=\?)"#)

    /// `=?UTF-8?B?...?=` / `=?ISO-8859-1?Q?...?=` → text. Whitespace between two encoded
    /// words is dropped, as the RFC asks; anything undecodable is left as it was.
    static func decodeEncodedWords(_ input: String) -> String {
        guard input.contains("=?") else { return input }
        let joined = betweenWords.stringByReplacingMatches(in: input, range: NSRange(input.startIndex..., in: input), withTemplate: "$1$2")
        var result = ""
        var cursor = joined.startIndex
        for match in encodedWord.matches(in: joined, range: NSRange(joined.startIndex..., in: joined)) {
            guard let whole = Range(match.range, in: joined), let cs = Range(match.range(at: 1), in: joined),
                  let kind = Range(match.range(at: 2), in: joined), let payload = Range(match.range(at: 3), in: joined) else { continue }
            result += joined[cursor..<whole.lowerBound]
            let charset = String(joined[cs]).split(separator: "*").first.map(String.init)
            let bytes: Data?
            if joined[kind].lowercased() == "b" {
                bytes = Data(base64Encoded: String(joined[payload]), options: .ignoreUnknownCharacters)
            } else {
                bytes = decodeQ(String(joined[payload]))
            }
            if let bytes, let encoding = encoding(named: charset), let text = String(data: bytes, encoding: encoding) {
                result += text
            } else {
                result += joined[whole]
            }
            cursor = whole.upperBound
        }
        result += joined[cursor...]
        return result
    }

    private static func decodeQ(_ s: String) -> Data? {
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "_" {
                out.append(0x20)
            } else if c == "=", let end = s.index(i, offsetBy: 3, limitedBy: s.endIndex),
                      let byte = UInt8(s[s.index(after: i)..<end], radix: 16) {
                out.append(byte)
                i = end
                continue
            } else if let ascii = c.asciiValue {
                out.append(ascii)
            } else {
                return nil
            }
            i = s.index(after: i)
        }
        return out
    }

    // MARK: HTML → text

    /// A plain-text rendering good enough for previews and full-text search.
    static func plainText(fromHTML html: String) -> String {
        var s = html
        for pattern in [#"<script[\s\S]*?</script>"#, #"<style[\s\S]*?</style>"#, #"<head[\s\S]*?</head>"#, #"<!--[\s\S]*?-->"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: #"<(br|/p|/div|/tr|/li|/h[1-6]|/blockquote|/pre|/table)\b[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #" ?\n ?"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let entity = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "hellip": "…", "mdash": "—",
        "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "copy": "©", "reg": "®", "trade": "™",
        "eacute": "é", "egrave": "è", "agrave": "à", "ccedil": "ç", "ecirc": "ê", "ocirc": "ô", "ucirc": "û", "icirc": "î",
        "euml": "ë", "iuml": "ï", "uuml": "ü", "ouml": "ö", "auml": "ä", "middot": "·", "bull": "•", "laquo": "«", "raquo": "»",
        "euro": "€", "pound": "£", "times": "×", "zwnj": "", "zwj": "", "shy": "",
    ]

    /// Gmail's `snippet` and HTML bodies carry entities (`&#39;`, `&amp;`…).
    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var result = ""
        var cursor = s.startIndex
        for match in entity.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let whole = Range(match.range, in: s), let name = Range(match.range(at: 1), in: s) else { continue }
            result += s[cursor..<whole.lowerBound]
            let token = String(s[name])
            if token.hasPrefix("#x") || token.hasPrefix("#X"), let v = UInt32(token.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(v) {
                result.unicodeScalars.append(scalar)
            } else if token.hasPrefix("#"), let v = UInt32(token.dropFirst()), let scalar = Unicode.Scalar(v) {
                result.unicodeScalars.append(scalar)
            } else if let replacement = namedEntities[token] {
                result += replacement
            } else {
                result += s[whole]
            }
            cursor = whole.upperBound
        }
        result += s[cursor...]
        return result
    }
}

/// Makes an HTML email safe to show: no scripts, frames, forms or event handlers survive, and
/// the document carries a Content-Security-Policy so nothing loads from the network unless the
/// reader explicitly allows remote images. The web view also runs with JavaScript off.
enum HTMLSanitizer {
    static func sanitize(_ html: String) -> String {
        var s = html
        for pattern in [#"<script[\s\S]*?</script>"#, #"<script[^>]*/?>"#, #"<iframe[\s\S]*?</iframe>"#, #"<iframe[^>]*/?>"#,
                        #"<object[\s\S]*?</object>"#, #"<embed[^>]*/?>"#, #"<applet[\s\S]*?</applet>"#, #"<link[^>]*/?>"#,
                        #"<meta[^>]*/?>"#, #"<base[^>]*/?>"#, #"</?form[^>]*>"#, #"<input[^>]*/?>"#, #"<button[\s\S]*?</button>"#,
                        #"<!--[\s\S]*?-->"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // on*= handlers and javascript: links.
        s = s.replacingOccurrences(of: #"\s+on[a-zA-Z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"(href|src|action|formaction)\s*=\s*(["']?)\s*javascript:[^"'\s>]*"#, with: "$1=$2#", options: [.regularExpression, .caseInsensitive])
        return s
    }

    /// Wraps a sanitized fragment (or escaped plain text) in a document with Desk's reading
    /// styles. HTML mail is shown on white paper in both appearances: senders design for a light
    /// background and set text colours without backgrounds often enough that recolouring is unsafe.
    static func document(body: String, allowRemoteImages: Bool, plainText: Bool = false) -> String {
        let images = allowRemoteImages ? "img-src data: cid: https: http:;" : "img-src data: cid:;"
        // Plain text has no sender styling to clash with, so it follows the app's appearance.
        let scheme = plainText ? "light dark" : "light"
        let dark = plainText ? """
        @media (prefers-color-scheme: dark) { html, body { background: #232220; } body { color: #ECE8E1; } a { color: #7FA3E0; } blockquote { color: #8F8B84; border-color: #45423D; } }
        """ : ""
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; \(images) style-src 'unsafe-inline'; font-src data:;">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: \(scheme); }
        html, body { margin: 0; padding: 0; background: #FFFFFF; }
        body { padding: 2px 0 24px; color: #242424; font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; word-wrap: break-word; overflow-wrap: anywhere; }
        img { max-width: 100%; height: auto; }
        table { max-width: 100%; }
        pre { white-space: pre-wrap; font: 13px Menlo, monospace; }
        blockquote { margin: 8px 0; padding-left: 12px; border-left: 2px solid #D9D4CB; color: #737373; }
        a { color: #527FC9; }
        .desk-plain { white-space: pre-wrap; }
        \(dark)</style></head><body>\(body)</body></html>
        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let urlPattern = try! NSRegularExpression(pattern: #"https?://[^\s<>"')\]]+"#)

    /// Plain-text mail as HTML: escaped, line breaks kept, URLs clickable. Links are found in
    /// the raw text first, so escaping never leaks into them (or they into it).
    static func fragment(fromPlainText text: String) -> String {
        var html = ""
        var cursor = text.startIndex
        for match in urlPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            html += escape(String(text[cursor..<range.lowerBound]))
            var url = String(text[range])
            // Trailing punctuation belongs to the sentence, not the link.
            var trailing = ""
            while let last = url.last, ".,;:!?".contains(last) {
                trailing.insert(last, at: trailing.startIndex)
                url.removeLast()
            }
            let escapedURL = escape(url)
            html += "<a href=\"\(escapedURL)\">\(escapedURL)</a>" + escape(trailing)
            cursor = range.upperBound
        }
        html += escape(String(text[cursor...]))
        return "<div class=\"desk-plain\">\(html)</div>"
    }
}
