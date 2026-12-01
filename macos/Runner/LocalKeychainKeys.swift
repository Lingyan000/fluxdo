import FlutterMacOS
import Security

enum LocalKeychainKeys {
  static func register(with engine: FlutterEngine) {
    let channel = FlutterMethodChannel(name: "com.fluxdo/local_keychain",
                                       binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "listKeys" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: String],
            let service = args["service"], !service.isEmpty,
            let prefix = args["prefix"], !prefix.isEmpty else {
        result(FlutterError(code: "invalid_arguments", message: "需要钥匙串服务名和键前缀", details: nil))
        return
      }
      do {
        result(try keys(service: service, prefix: prefix))
      } catch {
        result(FlutterError(code: "keychain_query_failed", message: error.localizedDescription,
                            details: (error as NSError).code))
      }
    }
  }

  // 本地钥匙串批量匹配密码时只返回属性，调用方按匹配的键单独读取或删除。
  static func keys(service: String, prefix: String) throws -> [String] {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service,
      kSecAttrSynchronizable: false, kSecMatchLimit: kSecMatchLimitAll,
      kSecReturnAttributes: true,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    guard let items = result as? [[CFString: Any]] else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
    }
    return items.compactMap { $0[kSecAttrAccount] as? String }.filter { $0.hasPrefix(prefix) }
  }
}
