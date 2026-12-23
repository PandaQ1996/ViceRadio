import Foundation

/// `X-MS-Device-Info` 请求头（移植自 iGreenLight（MIT）Sources/API/DeviceInfo.swift）。
/// 固定使用 Greenlight 同款客户端身份（app 21.1.98 / SDK 8.5.3 / Chrome 119）。
enum XboxDeviceInfo {
    static let appVersion = "21.1.98"
    static let sdkVersion = "8.5.3"
    static let browserVersion = "119.0"
    static let osName = "windows"

    static func header(width: Int, height: Int) -> String {
        let info: [String: Any] = [
            "appInfo": ["env": ["clientAppId": "www.xbox.com", "clientAppType": "browser",
                                "clientAppVersion": appVersion, "clientSdkVersion": sdkVersion,
                                "httpEnvironment": "prod", "sdkInstallId": ""]],
            "dev": [
                "hw": ["make": "Microsoft", "model": "unknown", "sdktype": "web"],
                "os": ["name": osName, "ver": "22631.2715", "platform": "desktop"],
                "displayInfo": ["dimensions": ["widthInPixels": width, "heightInPixels": height],
                                "pixelDensity": ["dpiX": 2, "dpiY": 2]],
                "browser": ["browserName": "chrome", "browserVersion": browserVersion],
            ],
        ]
        return String(data: XboxHTTP.jsonBody(info), encoding: .utf8) ?? "{}"
    }
}
