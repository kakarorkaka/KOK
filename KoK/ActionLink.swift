import Foundation

nonisolated enum ActionLink {
    private static let explicitTrackingParameterNames: Set<String> = [
        "fbclid",
        "gclid",
        "dclid",
        "gbraid",
        "wbraid",
        "msclkid",
        "twclid",
        "ttclid",
        "yclid",
        "igshid",
        "li_fat_id",
        "mc_cid",
        "mc_eid",
        "mkt_tok",
        "gclsrc",
        "gad_source",
        "srsltid",
    ]

    static func validated(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ActionLinkError.empty
        }

        let containsWhitespaceOrControl = trimmed.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
        }
        guard !containsWhitespaceOrControl else {
            throw ActionLinkError.containsWhitespace
        }

        guard !trimmed.unicodeScalars.contains(where: { $0.value == 0x5C }) else {
            throw ActionLinkError.invalidFormat
        }

        guard hasValidPercentEncoding(trimmed) else {
            throw ActionLinkError.invalidPercentEncoding
        }

        guard let schemeSeparator = trimmed.range(of: "://") else {
            throw ActionLinkError.invalidFormat
        }

        let scheme = trimmed[..<schemeSeparator.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw ActionLinkError.unsupportedScheme
        }

        let authorityStart = schemeSeparator.upperBound
        let authorityEnd = trimmed[authorityStart...].firstIndex { character in
            character == "/" || character == "?" || character == "#"
        } ?? trimmed.endIndex
        try validateAuthority(trimmed[authorityStart..<authorityEnd])

        guard let url = URL(string: trimmed, encodingInvalidCharacters: true) else {
            throw ActionLinkError.invalidFormat
        }
        guard let parsedScheme = url.scheme?.lowercased(),
              parsedScheme == "http" || parsedScheme == "https" else {
            throw ActionLinkError.unsupportedScheme
        }
        guard let host = url.host, !host.isEmpty else {
            throw ActionLinkError.missingHost
        }
        guard url.user == nil, url.password == nil else {
            throw ActionLinkError.credentials
        }

        return trimmed
    }

    static func cleaned(_ input: String) throws -> String {
        let url = try validated(input)
        guard let queryMarker = url.firstIndex(of: "?") else {
            return url
        }
        if let fragmentMarker = url.firstIndex(of: "#"), fragmentMarker < queryMarker {
            return url
        }

        let queryStart = url.index(after: queryMarker)
        let queryEnd = url.firstIndex(of: "#") ?? url.endIndex
        let rawQuery = url[queryStart..<queryEnd]
        let items = rawQuery.split(separator: "&", omittingEmptySubsequences: false)

        var retainedItems: [Substring] = []
        retainedItems.reserveCapacity(items.count)
        var removedTrackingParameter = false

        for item in items {
            guard !item.isEmpty else {
                retainedItems.append(item)
                continue
            }

            let keyEnd = item.firstIndex(of: "=") ?? item.endIndex
            let rawKey = item[..<keyEnd]
            if isTrackingParameter(rawKey) {
                removedTrackingParameter = true
            } else {
                retainedItems.append(item)
            }
        }

        guard removedTrackingParameter else {
            return url
        }

        let prefix = url[..<queryMarker]
        let suffix = url[queryEnd...]
        guard !retainedItems.allSatisfy({ $0.isEmpty }) else {
            return String(prefix) + String(suffix)
        }

        let retainedQuery = retainedItems.joined(separator: "&")
        return String(prefix) + "?" + retainedQuery + String(suffix)
    }

    private static func validateAuthority(_ authority: Substring) throws {
        guard !authority.isEmpty else {
            throw ActionLinkError.missingHost
        }
        guard !authority.contains("@") else {
            throw ActionLinkError.credentials
        }

        if authority.hasPrefix("[") {
            let hostStart = authority.index(after: authority.startIndex)
            guard let closingBracket = authority[hostStart...].firstIndex(of: "]"),
                  closingBracket > hostStart else {
                throw ActionLinkError.invalidFormat
            }

            let remainder = authority[authority.index(after: closingBracket)...]
            if !remainder.isEmpty {
                guard remainder.hasPrefix(":") else {
                    throw ActionLinkError.invalidFormat
                }
                try validatePort(remainder.dropFirst())
            }
        } else {
            let pieces = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else {
                throw ActionLinkError.invalidFormat
            }
            guard !pieces[0].isEmpty else {
                throw ActionLinkError.missingHost
            }
            if pieces.count == 2 {
                try validatePort(pieces[1])
            }
        }
    }

    private static func validatePort(_ port: Substring) throws {
        guard !port.isEmpty else {
            return
        }

        let isDigits = port.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x30 && scalar.value <= 0x39
        }
        guard isDigits, let portNumber = Int(port), (0...65_535).contains(portNumber) else {
            throw ActionLinkError.invalidPort
        }
    }

    private static func isTrackingParameter(_ rawKey: Substring) -> Bool {
        guard let decodedKey = String(rawKey).removingPercentEncoding else {
            return false
        }

        let normalizedKey = decodedKey.lowercased()
        return normalizedKey.hasPrefix("utm_")
            || explicitTrackingParameterNames.contains(normalizedKey)
    }

    private static func hasValidPercentEncoding(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        var index = 0

        while index < scalars.count {
            if scalars[index].value == 0x25 {
                guard index + 2 < scalars.count,
                      isHexDigit(scalars[index + 1]),
                      isHexDigit(scalars[index + 2]) else {
                    return false
                }
                index += 3
            } else {
                index += 1
            }
        }

        return true
    }

    private static func isHexDigit(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x46, 0x61...0x66:
            return true
        default:
            return false
        }
    }
}

private nonisolated enum ActionLinkError: LocalizedError, Sendable {
    case empty
    case containsWhitespace
    case invalidPercentEncoding
    case unsupportedScheme
    case missingHost
    case credentials
    case invalidPort
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .empty:
            return "网址不能为空。"
        case .containsWhitespace:
            return "网址不能包含空白、换行或控制字符。"
        case .invalidPercentEncoding:
            return "网址包含无效的百分号编码。"
        case .unsupportedScheme:
            return "仅支持 http 或 https 网址。"
        case .missingHost:
            return "网址缺少有效主机名。"
        case .credentials:
            return "网址不能包含用户名或密码凭据。"
        case .invalidPort:
            return "网址端口无效。"
        case .invalidFormat:
            return "网址格式无效。"
        }
    }
}
