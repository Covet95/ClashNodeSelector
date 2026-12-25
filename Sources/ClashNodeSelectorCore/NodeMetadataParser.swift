import Foundation

public enum NodeMetadataParser {
    private static let noisePatterns: [NSRegularExpression] = {
        let rawPatterns = [
            #"(?i)hysteria\s*2?"#,
            #"(?i)\bhy2\b"#,
            #"(?i)http/?[123](?:\.\d+)?"#,
            #"(?i)\bh[23]\b"#,
            #"(?i)v2ray"#,
            #"(?i)xray"#,
            #"(?i)ipv[46]"#,
            #"(?i)\bv[46]\b"#,
            #"(?i)x86_64|x86|x64|arm64"#,
            #"(?i)tls\s*1\.[23]"#,
            #"(?i)tuic\s*v?\d*"#,
            #"(?i)socks5?"#,
            #"(?i)shadowsocksr?"#,
            #"(?i)\d+(?:\.\d+)?\s*(?:gbps|mbps|kbps|tb|gb|mb)\b"#,
            #"(?i)(?:no\.|node[-_\s]*|#)\s*\d+"#
        ]
        return rawPatterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let chinesePrefixRegex = try! NSRegularExpression(
        pattern: #"倍率\s*[:：×xX*]?\s*(\d+(?:\.\d+)?)"#
    )
    private static let chineseSuffixRegex = try! NSRegularExpression(
        pattern: #"(\d+(?:\.\d+)?)\s*倍(?:率)?"#
    )
    private static let delimiterSuffixXRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\[\(\{【（\|丨\-_/,:：])(\d+(?:\.\d+)?)\s*[xX×](?=$|[\s\]\)\}】）\|丨\-_/,;])"#
    )
    private static let delimiterPrefixXRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\[\(\{【（\|丨,:：])[*xX×]\s*(\d+(?:\.\d+)?)(?=$|[\s\]\)\}】）\|丨\-_/,;])"#
    )
    private static let premiumHintRegex = try! NSRegularExpression(
        pattern: #"(?i)(iplc|iepl|专线|家宽|住宅|原生|游戏专线|bGP专线)"#
    )

    private static let regionRules: [(code: String, regex: NSRegularExpression)] = {
        let definitions: [(String, String)] = [
            ("HK", #"(?:🇭🇰|香港|\bHK\b|\bHKG\b|Hong\s*Kong)"#),
            ("TW", #"(?:🇹🇼|台湾|台灣|\bTW\b|\bTPE\b|Taiwan)"#),
            ("JP", #"(?:🇯🇵|日本|东京|大阪|\bJP\b|\bJPN\b|\bNRT\b|\bTYO\b|\bKIX\b|Japan|Tokyo|Osaka)"#),
            ("SG", #"(?:🇸🇬|新加坡|狮城|\bSG\b|\bSGP\b|\bSIN\b|Singapore)"#),
            ("US", #"(?:🇺🇸|美国|美國|洛杉矶|圣何塞|西雅图|硅谷|\bUS\b|\bUSA\b|\bLAX\b|\bSJC\b|\bSEA\b)"#),
            ("KR", #"(?:🇰🇷|韩国|韓國|首尔|\bKR\b|\bKOR\b|\bICN\b|Korea|Seoul)"#),
            ("UK", #"(?:🇬🇧|英国|英國|伦敦|\bUK\b|\bGBR\b|\bLHR\b|London)"#),
            ("DE", #"(?:🇩🇪|德国|德國|法兰克福|\bDE\b|\bDEU\b|\bFRA\b|Germany|Frankfurt)"#),
            ("NL", #"(?:🇳🇱|荷兰|阿姆斯特丹|\bNL\b|\bAMS\b|Netherlands)"#),
            ("CA", #"(?:🇨🇦|加拿大|多伦多|温哥华|\bCA\b|\bCAN\b|Canada)"#),
            ("AU", #"(?:🇦🇺|澳大利亚|澳洲|悉尼|\bAU\b|\bAUS\b|\bSYD\b|Australia)"#)
        ]
        return definitions.compactMap { code, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            return (code, regex)
        }
    }()

    public static func parse(name: String) -> NodeMetadata {
        let sanitized = sanitizeNoise(in: name)
        var candidates: [Double] = []

        candidates.append(contentsOf: extractNumbers(in: sanitized, using: chinesePrefixRegex, allowLeadingZeroInt: false))
        candidates.append(contentsOf: extractNumbers(in: sanitized, using: chineseSuffixRegex, allowLeadingZeroInt: false))
        candidates.append(contentsOf: extractNumbers(in: sanitized, using: delimiterSuffixXRegex, allowLeadingZeroInt: false))
        candidates.append(contentsOf: extractNumbers(in: sanitized, using: delimiterPrefixXRegex, allowLeadingZeroInt: false))

        let validMultipliers = candidates.filter { $0 >= 0.0 && $0 <= 50.0 }
        let hasExplicit = !validMultipliers.isEmpty
        let resolvedMultiplier = validMultipliers.max() ?? 1.0

        let fullRange = NSRange(name.startIndex..<name.endIndex, in: name)
        let hasPremium = premiumHintRegex.firstMatch(in: name, range: fullRange) != nil
        let region = detectRegion(in: name, range: fullRange)

        return NodeMetadata(
            multiplier: resolvedMultiplier,
            hasExplicitMultiplier: hasExplicit,
            hasPremiumLineHint: hasPremium,
            regionCode: region
        )
    }

    private static func sanitizeNoise(in text: String) -> String {
        var working = text
        for regex in noisePatterns {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = regex.stringByReplacingMatches(in: working, range: range, withTemplate: " ")
        }
        return working
    }

    private static func extractNumbers(
        in text: String,
        using regex: NSRegularExpression,
        allowLeadingZeroInt: Bool
    ) -> [Double] {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)
        var results: [Double] = []

        for match in matches where match.numberOfRanges >= 2 {
            let groupRange = match.range(at: 1)
            guard let swiftRange = Range(groupRange, in: text) else { continue }
            let token = String(text[swiftRange])

            // Exclude serial numbers like "01x" or "02x" while allowing "0x" and "0.1x".
            if !allowLeadingZeroInt,
               !token.contains("."),
               token.count >= 2,
               token.hasPrefix("0") {
                continue
            }

            if let value = Double(token) {
                results.append(value)
            }
        }
        return results
    }

    private static func detectRegion(in text: String, range: NSRange) -> String? {
        for rule in regionRules {
            if rule.regex.firstMatch(in: text, range: range) != nil {
                return rule.code
            }
        }
        return nil
    }
}
