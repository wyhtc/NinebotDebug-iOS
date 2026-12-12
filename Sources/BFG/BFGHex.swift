import Foundation

/// BFGHex helpers. Kept byte-exact with the Android reference implementation.
enum BFGHex {
    static func decode(_ s: String) throws -> Data {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count % 2 == 0 else { throw BfgError.protocolViolation("odd hex length") }
        var out = Data(capacity: trimmed.count / 2)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else {
                throw BfgError.protocolViolation("bad hex")
            }
            out.append(byte)
            index = next
        }
        return out
    }

    static func encode(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    static func u8(_ data: Data, _ offset: Int) -> Int {
        guard offset >= 0, offset < data.count else { return -1 }
        return Int(data[data.startIndex + offset])
    }

    static func le16(_ data: Data, _ offset: Int) -> Int {
        u8(data, offset) | (u8(data, offset + 1) << 8)
    }

    static func slice(_ data: Data, _ start: Int, _ end: Int) -> Data {
        let lower = max(0, min(start, data.count))
        let upper = max(lower, min(end, data.count))
        return data.subdata(in: lower..<upper)
    }
}

enum BfgError: LocalizedError {
    case protocolViolation(String)
    case transport(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .protocolViolation(let message): return message
        case .transport(let message): return message
        case .cancelled: return "操作已取消"
        }
    }
}
