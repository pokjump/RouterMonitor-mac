import Foundation
import CommonCrypto
import Security

/// Kryptografia używana przez panel TP-Link "tpos" (Archer C80 i pokrewne):
/// - XOR-owe "orgAuthPwd" do budowy tokenu sesji,
/// - RSA PKCS#1 v1.5 (klucz 512-bit podawany jako hex n/e),
/// - AES-128-CBC/PKCS7 z kluczem i IV będącymi 16-znakowymi stringami hex.
enum TPCrypto {
    static let passwordKey = "RDpbLfCPsJZ7fiv"
    static let passwordEncoding =
        "yLwVl0zKqws7LgKPRQ84Mdt708T1qQ3Ha7xv3H7NyU84p21BriUWBU43odz3iP4rBL3cD02KZciXTysVXiV8" +
        "ngg6vL48rPJyAUw0HurW20xqxv9aYb4M9wK1Ae0wlro510qXeU07kV57fQMc8L6aLgMLwygtc0F10a0Dg70T" +
        "OoouyFhdysuRMO51yY5ZlOZZLEal1h0t9YQW0Ko7oBwmCAHoic4HYbUyVeU3sfQ1xtXcPcf1aT303wAQhv66qzW"

    /// Odpowiednik `securityEncode` z panelu: XOR znaków hasła i klucza, wynik mapowany na alfabet `encoding`.
    static func xorEncode(_ password: String, key: String, encoding: String) -> String {
        let pad = Unicode.Scalar(187)!
        var p = Array(password.unicodeScalars)
        var k = Array(key.unicodeScalars)
        let enc = Array(encoding.unicodeScalars)
        guard !enc.isEmpty else { return "" }
        let n = max(p.count, k.count)
        while p.count < n { p.append(pad) }
        while k.count < n { k.append(pad) }
        var out = String.UnicodeScalarView()
        for i in 0..<n {
            out.append(enc[Int((p[i].value ^ k[i].value) % UInt32(enc.count))])
        }
        return String(out)
    }

    /// Kodowanie jak Python `urllib.parse.quote(s, safe='!()*')`.
    static func quote(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-~")
        allowed.insert(charactersIn: "!()*")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Jak JS `encodeURIComponent`.
    static func encodeURIComponent(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func randomHex(bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return b.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: AES-128-CBC

    static func aes(_ op: CCOperation, data: Data, key: String, iv: String) -> Data? {
        let keyBytes = Array(key.utf8), ivBytes = Array(iv.utf8)
        guard keyBytes.count == kCCKeySizeAES128, ivBytes.count == kCCBlockSizeAES128 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let status = data.withUnsafeBytes { raw in
            CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    keyBytes, keyBytes.count, ivBytes,
                    raw.baseAddress, data.count, &out, out.count, &moved)
        }
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(moved))
    }

    static func aesEncryptBase64(_ text: String, key: String, iv: String) -> String? {
        aes(CCOperation(kCCEncrypt), data: Data(text.utf8), key: key, iv: iv)?.base64EncodedString()
    }

    static func aesDecryptBase64(_ b64: String, key: String, iv: String) -> String? {
        let clean = b64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: clean, options: .ignoreUnknownCharacters),
              let plain = aes(CCOperation(kCCDecrypt), data: data, key: key, iv: iv) else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    // MARK: RSA PKCS#1 v1.5 (własna arytmetyka – Security.framework nie przyjmuje kluczy 512-bitowych)

    static func rsaEncryptHex(_ message: String, modulusHex: String, exponentHex: String) -> String? {
        guard let n = BigUInt(hex: modulusHex), let e = BigUInt(hex: exponentHex), !n.isZero else { return nil }
        let k = (n.bitWidth + 7) / 8
        let m = Array(message.utf8)
        guard m.count <= k - 11 else { return nil }
        var em = [UInt8](repeating: 0, count: k)
        em[1] = 0x02
        let psLen = k - m.count - 3
        var ps = [UInt8](repeating: 0, count: psLen)
        _ = SecRandomCopyBytes(kSecRandomDefault, psLen, &ps)
        for i in 0..<psLen {
            while ps[i] == 0 {
                var b: UInt8 = 0
                _ = SecRandomCopyBytes(kSecRandomDefault, 1, &b)
                ps[i] = b
            }
            em[2 + i] = ps[i]
        }
        em[2 + psLen] = 0
        for (i, byte) in m.enumerated() { em[3 + psLen + i] = byte }
        let c = BigUInt.modPow(BigUInt(bigEndian: em), e, n)
        return c.toBigEndian(length: k).map { String(format: "%02x", $0) }.joined()
    }
}

/// Minimalna liczba całkowita bez znaku (limby 32-bit, little-endian) wystarczająca do RSA na małych kluczach.
struct BigUInt: Equatable {
    var limbs: [UInt32]

    init(limbs: [UInt32]) { self.limbs = limbs; normalize() }

    init?(hex: String) {
        let h = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !h.isEmpty, h.allSatisfy({ $0.isHexDigit }) else { return nil }
        var bytes = [UInt8]()
        var chars = Array(h)
        if chars.count % 2 == 1 { chars.insert("0", at: 0) }
        var i = 0
        while i < chars.count {
            bytes.append(UInt8(String(chars[i...i + 1]), radix: 16)!)
            i += 2
        }
        self.init(bigEndian: bytes)
    }

    init(bigEndian bytes: [UInt8]) {
        var l = [UInt32]()
        var idx = bytes.count
        while idx > 0 {
            let start = max(0, idx - 4)
            var v: UInt32 = 0
            for b in bytes[start..<idx] { v = (v << 8) | UInt32(b) }
            l.append(v)
            idx = start
        }
        self.init(limbs: l)
    }

    mutating func normalize() { while let last = limbs.last, last == 0 { limbs.removeLast() } }

    var isZero: Bool { limbs.isEmpty }

    var bitWidth: Int {
        guard let last = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    func bit(_ i: Int) -> Bool {
        let li = i / 32
        guard li < limbs.count else { return false }
        return (limbs[li] >> UInt32(i % 32)) & 1 == 1
    }

    func toBigEndian(length: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: length)
        for (li, limb) in limbs.enumerated() {
            for b in 0..<4 {
                let pos = length - 1 - (li * 4 + b)
                if pos >= 0 { out[pos] = UInt8((limb >> UInt32(b * 8)) & 0xff) }
            }
        }
        return out
    }

    static func compare(_ a: BigUInt, _ b: BigUInt) -> Int {
        if a.limbs.count != b.limbs.count { return a.limbs.count < b.limbs.count ? -1 : 1 }
        var i = a.limbs.count - 1
        while i >= 0 {
            if a.limbs[i] != b.limbs[i] { return a.limbs[i] < b.limbs[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    static func add(_ a: BigUInt, _ b: BigUInt) -> BigUInt {
        let n = max(a.limbs.count, b.limbs.count)
        var r = [UInt32](repeating: 0, count: n + 1)
        var carry: UInt64 = 0
        for i in 0..<n {
            let s = UInt64(i < a.limbs.count ? a.limbs[i] : 0) + UInt64(i < b.limbs.count ? b.limbs[i] : 0) + carry
            r[i] = UInt32(truncatingIfNeeded: s)
            carry = s >> 32
        }
        r[n] = UInt32(carry)
        return BigUInt(limbs: r)
    }

    /// a - b, zakłada a >= b
    static func sub(_ a: BigUInt, _ b: BigUInt) -> BigUInt {
        var r = a.limbs
        var borrow: Int64 = 0
        for i in 0..<r.count {
            var d = Int64(r[i]) - Int64(i < b.limbs.count ? b.limbs[i] : 0) - borrow
            if d < 0 { d += 1 << 32; borrow = 1 } else { borrow = 0 }
            r[i] = UInt32(d)
        }
        return BigUInt(limbs: r)
    }

    static func shl1(_ a: BigUInt) -> BigUInt {
        var r = [UInt32](repeating: 0, count: a.limbs.count + 1)
        var carry: UInt32 = 0
        for i in 0..<a.limbs.count {
            r[i] = (a.limbs[i] << 1) | carry
            carry = a.limbs[i] >> 31
        }
        r[a.limbs.count] = carry
        return BigUInt(limbs: r)
    }

    static func mod(_ a: BigUInt, _ n: BigUInt) -> BigUInt {
        var r = BigUInt(limbs: [])
        var i = a.bitWidth - 1
        while i >= 0 {
            r = shl1(r)
            if a.bit(i) { r = add(r, BigUInt(limbs: [1])) }
            if compare(r, n) >= 0 { r = sub(r, n) }
            i -= 1
        }
        return r
    }

    /// (a*b) mod n metodą "przesuń i dodaj"; a, b < n.
    static func mulMod(_ a: BigUInt, _ b: BigUInt, _ n: BigUInt) -> BigUInt {
        var r = BigUInt(limbs: [])
        var i = b.bitWidth - 1
        while i >= 0 {
            r = shl1(r)
            if compare(r, n) >= 0 { r = sub(r, n) }
            if b.bit(i) {
                r = add(r, a)
                if compare(r, n) >= 0 { r = sub(r, n) }
            }
            i -= 1
        }
        return r
    }

    static func modPow(_ base: BigUInt, _ exp: BigUInt, _ n: BigUInt) -> BigUInt {
        var result = BigUInt(limbs: [1])
        let b = mod(base, n)
        var i = exp.bitWidth - 1
        while i >= 0 {
            result = mulMod(result, result, n)
            if exp.bit(i) { result = mulMod(result, b, n) }
            i -= 1
        }
        return result
    }
}
