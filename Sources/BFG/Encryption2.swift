import Foundation
import CommonCrypto

/// Ninebot Encryption2 helper.
///
/// Password/session keys are held in memory only. This type never logs them.
final class Encryption2 {
    struct Decoded {
        let plain: Data
        let counter: Int
        let macOk: Bool
    }

    static let dataBasic: Data = try! BFGHex.decode("97CFB802844143DE56002B3B34780A5D")

    private let initialKey: Data
    private let nameKeyMaterial: Data
    private var sessionKey: Data?
    private var authParam: Data?

    init(bluetoothName: String) {
        let name = Data(bluetoothName.utf8)
        initialKey = Self.deriveKey(name, Self.dataBasic)
        if name.count <= 16 {
            nameKeyMaterial = Self.pad16(name)
        } else {
            nameKeyMaterial = Self.pad16(name.suffix(16))
        }
    }

    static func deriveKey(_ a: Data, _ b: Data) -> Data {
        var input = Self.pad16(a)
        input.append(Self.pad16(b))
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        input.withUnsafeBytes { raw in
            _ = CC_SHA1(raw.baseAddress, CC_LONG(input.count), &digest)
        }
        return Data(digest.prefix(16))
    }

    func establishSession(password16: Data, authParam16: Data) throws {
        guard password16.count == 16 else { throw BfgError.protocolViolation("password must be 16 bytes") }
        guard authParam16.count == 16 else { throw BfgError.protocolViolation("authParam must be 16 bytes") }
        authParam = authParam16
        sessionKey = Self.deriveKey(password16, authParam16)
    }

    func establishNameSession(authParam16: Data) throws {
        try establishSession(password16: nameKeyMaterial, authParam16: authParam16)
    }

    func encryptPreComm(_ plain: Data) throws -> Data {
        guard plain.count >= 7, BFGHex.u8(plain, 0) == 0x5A, BFGHex.u8(plain, 1) == 0xA5 else {
            throw BfgError.protocolViolation("invalid plain frame")
        }
        let body = BFGHex.slice(plain, 3, plain.count)
        let ks = try Self.aes(key: initialKey, block: Self.dataBasic)
        var encBody = Data(capacity: body.count)
        for (i, byte) in body.enumerated() {
            encBody.append(byte ^ ks[ks.startIndex + (i & 15)])
        }

        var sum = 0
        for byte in body { sum = (sum + Int(byte)) & 0xFFFF }
        let checksum = (~sum) & 0xFFFF

        var out = BFGHex.slice(plain, 0, 3)
        out.append(encBody)
        out.append(contentsOf: [0, 0, UInt8(checksum & 0xFF), UInt8((checksum >> 8) & 0xFF), 0, 0])
        return out
    }

    func decryptPreComm(_ encrypted: Data) throws -> Data {
        guard encrypted.count >= 9 else { throw BfgError.protocolViolation("short Enc2 frame") }
        let body = BFGHex.slice(encrypted, 3, encrypted.count - 6)
        let ks = try Self.aes(key: initialKey, block: Self.dataBasic)
        var plain = BFGHex.slice(encrypted, 0, 3)
        for (i, byte) in body.enumerated() {
            plain.append(byte ^ ks[ks.startIndex + (i & 15)])
        }
        return plain
    }

    func encryptSn(_ plain: Data, counter: Int) throws -> Data {
        try ensureSession()
        guard counter > 0, counter <= 0xFFFF else {
            throw BfgError.protocolViolation("counter out of range")
        }
        let body = BFGHex.slice(plain, 3, plain.count)
        let cipherBody = try cryptCtr(body, counter: counter)
        let tag = try encryptedTag(plain, counter: counter)

        var out = BFGHex.slice(plain, 0, 3)
        out.append(cipherBody)
        out.append(tag)
        out.append(contentsOf: [UInt8((counter >> 8) & 0xFF), UInt8(counter & 0xFF)])
        return out
    }

    func decryptSn(_ encrypted: Data) throws -> Decoded {
        try ensureSession()
        guard encrypted.count >= 9 else { throw BfgError.protocolViolation("short Enc2 frame") }
        let counter = (BFGHex.u8(encrypted, encrypted.count - 2) << 8) | BFGHex.u8(encrypted, encrypted.count - 1)
        let cipherBody = BFGHex.slice(encrypted, 3, encrypted.count - 6)
        let plainBody = try cryptCtr(cipherBody, counter: counter)
        var plain = BFGHex.slice(encrypted, 0, 3)
        plain.append(plainBody)
        let expected = try encryptedTag(plain, counter: counter)
        let got = BFGHex.slice(encrypted, encrypted.count - 6, encrypted.count - 2)
        return Decoded(plain: plain, counter: counter, macOk: expected == got)
    }

    private func cryptCtr(_ input: Data, counter: Int) throws -> Data {
        let key = try sessionKeyOrThrow()
        let nonce = self.nonce(counter)
        var out = Data(capacity: input.count)
        var blockIndex = 1
        var offset = 0
        while offset < input.count {
            var a = [UInt8](repeating: 0, count: 16)
            a[0] = 0x01
            for i in 0..<13 { a[1 + i] = nonce[i] }
            a[15] = UInt8(blockIndex & 0xFF)
            let ks = try Self.aes(key: key, block: Data(a))
            let n = min(16, input.count - offset)
            for i in 0..<n {
                out.append(input[input.startIndex + offset + i] ^ ks[ks.startIndex + i])
            }
            offset += 16
            blockIndex += 1
        }
        return out
    }

    private func encryptedTag(_ plain: Data, counter: Int) throws -> Data {
        let key = try sessionKeyOrThrow()
        let body = BFGHex.slice(plain, 3, plain.count)
        let nonce = self.nonce(counter)

        var b0 = [UInt8](repeating: 0, count: 16)
        b0[0] = 0x59
        for i in 0..<13 { b0[1 + i] = nonce[i] }
        b0[15] = UInt8(body.count & 0xFF)
        var x = try Self.aes(key: key, block: Data(b0))

        var aad = [UInt8](repeating: 0, count: 16)
        for i in 0..<min(3, plain.count) { aad[i] = plain[plain.startIndex + i] }
        x = try Self.aes(key: key, block: Self.xor16(x, Data(aad)))

        var offset = 0
        while offset < body.count {
            var block = [UInt8](repeating: 0, count: 16)
            let n = min(16, body.count - offset)
            for i in 0..<n { block[i] = body[body.startIndex + offset + i] }
            x = try Self.aes(key: key, block: Self.xor16(x, Data(block)))
            offset += 16
        }
        var tag = Data(x.prefix(4))

        var a0 = [UInt8](repeating: 0, count: 16)
        a0[0] = 0x01
        for i in 0..<13 { a0[1 + i] = nonce[i] }
        let s0 = try Self.aes(key: key, block: Data(a0))
        for i in 0..<min(4, s0.count) {
            tag[tag.startIndex + i] ^= s0[s0.startIndex + i]
        }
        return tag
    }

    private func nonce(_ counter: Int) -> [UInt8] {
        var n = [UInt8](repeating: 0, count: 13)
        n[2] = UInt8((counter >> 8) & 0xFF)
        n[3] = UInt8(counter & 0xFF)
        if let authParam {
            for i in 0..<min(8, authParam.count) { n[4 + i] = authParam[authParam.startIndex + i] }
        }
        return n
    }

    private func sessionKeyOrThrow() throws -> Data {
        guard let sessionKey else { throw BfgError.protocolViolation("session not established") }
        return sessionKey
    }

    private func ensureSession() throws {
        guard sessionKey != nil, authParam != nil else {
            throw BfgError.protocolViolation("session not established")
        }
    }

    static func aes(key: Data, block: Data) throws -> Data {
        guard key.count == 16 || key.count == 24 || key.count == 32 else {
            throw BfgError.protocolViolation("bad AES key length")
        }
        var out = [UInt8](repeating: 0, count: block.count + kCCBlockSizeAES128)
        var moved = 0
        let status = key.withUnsafeBytes { keyRaw -> CCCryptorStatus in
            block.withUnsafeBytes { dataRaw in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode),
                    keyRaw.baseAddress, key.count,
                    nil,
                    dataRaw.baseAddress, block.count,
                    &out, out.count,
                    &moved
                )
            }
        }
        guard status == kCCSuccess else {
            throw BfgError.protocolViolation("AES failure status=\(status)")
        }
        return Data(out.prefix(moved))
    }

    private static func xor16(_ a: Data, _ b: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 {
            let left = i < a.count ? a[a.startIndex + i] : 0
            let right = i < b.count ? b[b.startIndex + i] : 0
            out[i] = left ^ right
        }
        return Data(out)
    }

    private static func pad16(_ input: Data) -> Data {
        var out = Data(repeating: 0, count: 16)
        let n = min(16, input.count)
        if n > 0 { out.replaceSubrange(0..<n, with: input.prefix(n)) }
        return out
    }
}
