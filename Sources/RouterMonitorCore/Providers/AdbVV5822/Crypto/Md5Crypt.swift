import Foundation
import CryptoKit

/// Port of the router's own /js/md5_crypt.js (FreeBSD libcrypt md5_crypt).
public enum Md5Crypt {
    private static let itoa64 = Array("./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    private static let magic = "$1$"

    public static func crypt(key: String, salt rawSalt: String) -> String {
        var salt = rawSalt
        if salt.hasPrefix(magic) {
            salt = String(salt.dropFirst(magic.count))
        }

        if let dollarIdx = salt.firstIndex(of: "$") {
            let dist = salt.distance(from: salt.startIndex, to: dollarIdx)
            let saltLen = dist > 8 ? 8 : dist
            salt = String(salt.prefix(saltLen))
        } else {
            salt = String(salt.prefix(8))
        }

        let keyBytes = toBytes(key)
        let saltBytes = toBytes(salt)
        let magicBytes = toBytes(magic)

        var altInput = Data()
        altInput.append(contentsOf: keyBytes)
        altInput.append(contentsOf: saltBytes)
        altInput.append(contentsOf: keyBytes)
        var hash = md5(altInput)

        var ctx = Data()
        ctx.append(contentsOf: keyBytes)
        ctx.append(contentsOf: magicBytes)
        ctx.append(contentsOf: saltBytes)

        var i = keyBytes.count
        while i > 0 {
            let take = min(16, i)
            ctx.append(contentsOf: hash[0..<take])
            i -= 16
        }

        var j = keyBytes.count
        while j != 0 {
            if (j & 1) != 0 {
                ctx.append(0x00)
            } else {
                ctx.append(keyBytes.isEmpty ? 0x00 : keyBytes[0])
            }
            j >>= 1
        }

        hash = md5(ctx)

        for round in 0..<1000 {
            var r = Data()
            if (round & 1) != 0 {
                r.append(contentsOf: keyBytes)
            } else {
                r.append(contentsOf: hash)
            }
            if round % 3 != 0 {
                r.append(contentsOf: saltBytes)
            }
            if round % 7 != 0 {
                r.append(contentsOf: keyBytes)
            }
            if (round & 1) != 0 {
                r.append(contentsOf: hash)
            } else {
                r.append(contentsOf: keyBytes)
            }
            hash = md5(r)
        }

        var extended = hash
        extended.append(hash[5])

        var result = "\(magic)\(salt)$"
        for k in 0..<5 {
            let value = (Int(extended[k]) << 16) | (Int(extended[k + 6]) << 8) | Int(extended[k + 12])
            result.append(md5To64(value, count: 4))
        }
        result.append(md5To64(Int(extended[11]), count: 2))

        return result
    }

    private static func md5(_ data: Data) -> [UInt8] {
        Array(Insecure.MD5.hash(data: data))
    }

    private static func md5To64(_ value: Int, count: Int) -> String {
        var v = value
        var chars: [Character] = []
        chars.reserveCapacity(count)
        for _ in 0..<count {
            chars.append(itoa64[v & 0x3f])
            v >>= 6
        }
        return String(chars)
    }

    /// Matches JS chrsz=8 / C# (byte)s[i] truncation of UTF-16 code units.
    private static func toBytes(_ s: String) -> [UInt8] {
        s.utf16.map { UInt8(truncatingIfNeeded: $0) }
    }
}
