import Foundation
import CryptoKit

/// Reproduces the client-side hashing done by the router's /ui/login page (login_onsubmit()).
public enum LoginHash {
    public static func hmacSha256Hex(message: String, key: String) -> String {
        let symKey = SymmetricKey(data: Data(key.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symKey)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    public static func computeLoginFields(password: String, nonce: String) -> (userPwd: String, code998: String, code999: String) {
        let userPwd = hmacSha256Hex(message: password, key: nonce)
        let md5CryptOfPassword = Md5Crypt.crypt(key: password, salt: "")
        let codeHash = hmacSha256Hex(message: md5CryptOfPassword, key: nonce)
        return (userPwd, codeHash, codeHash)
    }
}
