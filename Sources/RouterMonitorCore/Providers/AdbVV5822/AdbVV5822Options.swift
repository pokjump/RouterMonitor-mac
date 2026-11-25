import Foundation

/// Connection settings for the ADB VV5822 "epicentro" panel (firmware VV5822_NETIA_7.6.0.0010).
public struct AdbVV5822Options: Sendable {
    public var baseAddress: URL
    public var username: String
    public var password: String
    public var loginPath: String
    public var logoutPath: String
    public var overviewPath: String
    public var homenetPath: String
    public var rebootPath: String
    public var rebootActionPath: String
    public var timeout: TimeInterval
    public var homenetTimeout: TimeInterval
    public var qosTimeout: TimeInterval
    public var maxRetries: Int
    public var rawDumpDirectory: String?

    public init(
        baseAddress: URL = URL(string: "http://192.168.1.1")!,
        username: String,
        password: String,
        loginPath: String = "/ui/login",
        logoutPath: String = "/ui/logout",
        overviewPath: String = "/ui/dboard",
        homenetPath: String = "/ui/dboard/homenet",
        rebootPath: String = "/ui/dboard/system/reboot?backto=home",
        rebootActionPath: String = "/ui/dboard/system/reboot/action",
        timeout: TimeInterval = 10,
        homenetTimeout: TimeInterval = 60,
        qosTimeout: TimeInterval = 60,
        maxRetries: Int = 3,
        rawDumpDirectory: String? = nil
    ) {
        self.baseAddress = baseAddress
        self.username = username
        self.password = password
        self.loginPath = loginPath
        self.logoutPath = logoutPath
        self.overviewPath = overviewPath
        self.homenetPath = homenetPath
        self.rebootPath = rebootPath
        self.rebootActionPath = rebootActionPath
        self.timeout = timeout
        self.homenetTimeout = homenetTimeout
        self.qosTimeout = qosTimeout
        self.maxRetries = maxRetries
        self.rawDumpDirectory = rawDumpDirectory
    }
}
