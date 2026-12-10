import Foundation
#if os(macOS)
import AppKit
import FlutterMacOS
#else
import Flutter
#endif

/// 保留系统交付的文件 URL 与访问授权，冷启动后再交给统一安装队列。
final class PluginFileHandler {
  static let shared = PluginFileHandler()

  private final class FileRecord {
    let token: String
    let dedupKey: String
    let originalURL: URL
    let scoped: Bool
    var pendingRetained: Bool = true
    var activeReaders: Int = 0
    private var stopped: Bool = false

    init(token: String, dedupKey: String, originalURL: URL, scoped: Bool) {
      self.token = token
      self.dedupKey = dedupKey
      self.originalURL = originalURL
      self.scoped = scoped
    }

    func stopIfNeeded() {
      guard !stopped else { return }
      stopped = true
      if scoped {
        originalURL.stopAccessingSecurityScopedResource()
      }
    }
  }

  private enum ReadPlan {
    case managed(FileRecord)
    case adHoc(url: URL, scoped: Bool)
    case invalidURI
    case staleBinding
  }

  /// 保护 records / pending / channel 绑定代次的串行状态队列。
  private let stateQueue = DispatchQueue(label: "com.fluxdo.plugin-files.state")
  /// 支持并发读取同一或多个插件文件，各读者独立持有引用计数。
  private let readerQueue = DispatchQueue(
    label: "com.fluxdo.plugin-files.reader",
    attributes: .concurrent
  )
  private let maxBytes = 2 * 1024 * 1024

  private var currentChannel: FlutterMethodChannel?
  private var bindingGeneration: UInt64 = 0
  private var recordsByToken: [String: FileRecord] = [:]
  private var pendingTokenByDedupKey: [String: String] = [:]
  private var pendingOrder: [String] = []
  #if os(macOS)
  private var terminateObserver: NSObjectProtocol?
  #endif

  private init() {
    #if os(macOS)
    // 仅在进程真正终止时清理全部待消费授权；关闭主窗口时应用仍在后台存活，绝不清空。
    terminateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.teardownAll()
    }
    #endif
  }

  @discardableResult
  func open(_ url: URL) -> Bool {
    guard url.isFileURL,
          url.pathExtension.lowercased() == "fluxplugin",
          url.query == nil,
          url.fragment == nil else {
      return false
    }
    let dedupKey = url.standardizedFileURL.absoluteString
    let channelToNotify: FlutterMethodChannel? = stateQueue.sync {
      // 同一归一化路径已在 pending 中时直接去重，不重复 start，也不增加消费数。
      if pendingTokenByDedupKey[dedupKey] != nil {
        return nil
      }
      let scoped = url.startAccessingSecurityScopedResource()
      let token = UUID().uuidString
      let record = FileRecord(
        token: token,
        dedupKey: dedupKey,
        originalURL: url,
        scoped: scoped
      )
      recordsByToken[token] = record
      pendingTokenByDedupKey[dedupKey] = token
      pendingOrder.append(token)
      return currentChannel
    }
    if let channelToNotify {
      DispatchQueue.main.async {
        channelToNotify.invokeMethod("filesAvailable", arguments: nil)
      }
    }
    return true
  }

  #if os(iOS)
  @discardableResult
  func register(registrar: FlutterPluginRegistrar) -> UInt64 {
    let generation = register(messenger: registrar.messenger())
    registrar.publish(PluginFileLifecycleBridge(generation: generation))
    return generation
  }
  #endif

  @discardableResult
  func register(messenger: FlutterBinaryMessenger) -> UInt64 {
    let channel = FlutterMethodChannel(
      name: "com.fluxdo/plugin_files",
      binaryMessenger: messenger
    )
    let (oldChannel, generation): (FlutterMethodChannel?, UInt64) = stateQueue.sync {
      let previous = currentChannel
      bindingGeneration &+= 1
      let nextGeneration = bindingGeneration
      currentChannel = channel
      return (previous, nextGeneration)
    }
    // 引擎重绑前先解绑旧 handler，避免旧代次回调继续消费新交付。
    oldChannel?.setMethodCallHandler(nil)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handleMethodCall(call, generation: generation, result: result)
    }
    return generation
  }

  /// 主引擎真正销毁时释放对应代次尚未消费的 pending 引用；
  /// 若已重绑到更新代次则忽略旧引擎迟到的 detach 回调。
  func detach(forGeneration generation: UInt64) {
    stateQueue.sync {
      guard generation == bindingGeneration else { return }
      currentChannel = nil
      bindingGeneration &+= 1
      releaseAllPendingLocked()
    }
  }

  func teardownAll() {
    stateQueue.sync {
      currentChannel = nil
      bindingGeneration &+= 1
      releaseAllPendingLocked()
    }
  }

  private func releaseAllPendingLocked() {
    let tokens = pendingOrder
    pendingOrder.removeAll()
    pendingTokenByDedupKey.removeAll()
    for token in tokens {
      guard let record = recordsByToken[token] else { continue }
      record.pendingRetained = false
      cleanupIfUnreferencedLocked(record)
    }
  }

  /// 仅当 pending 已消费且全部在途读者归零时，对最初 start==true 的原始 URL 调唯一一次 stop。
  private func cleanupIfUnreferencedLocked(_ record: FileRecord) {
    guard !record.pendingRetained, record.activeReaders == 0 else { return }
    if recordsByToken[record.token] === record {
      recordsByToken.removeValue(forKey: record.token)
    }
    record.stopIfNeeded()
  }

  private static func extractTokenAndURI(from arguments: Any?) -> (token: String?, uri: String?) {
    if let dict = arguments as? [String: Any] {
      let rawToken = dict["token"] as? String
      let token = (rawToken?.isEmpty == false) ? rawToken : nil
      let rawUri = dict["uri"] as? String
      let uri = (rawUri?.isEmpty == false) ? rawUri : nil
      return (token, uri)
    }
    if let raw = arguments as? String, !raw.isEmpty {
      if raw.lowercased().hasPrefix("file:") {
        return (nil, raw)
      }
      return (raw, nil)
    }
    return (nil, nil)
  }

  private func handleMethodCall(
    _ call: FlutterMethodCall,
    generation: UInt64,
    result: @escaping FlutterResult
  ) {
    switch call.method {
    case "takePendingFiles":
      // 确认或失败后由 Dart 释放；重复拉取只读，不增加引用或消费数。
      let items: [[String: String]] = stateQueue.sync {
        guard generation == bindingGeneration else { return [] }
        return pendingOrder.compactMap { token in
          guard let record = recordsByToken[token], record.pendingRetained else { return nil }
          return [
            "uri": record.dedupKey,
            "token": record.token,
          ]
        }
      }
      result(items)

    case "releaseFile":
      let parsed = Self.extractTokenAndURI(from: call.arguments)
      stateQueue.sync {
        // 旧代次 release 无权消费新交付。
        guard generation == bindingGeneration else { return }
        let targetRecord: FileRecord?
        if let token = parsed.token {
          targetRecord = recordsByToken[token]
        } else if let uriString = parsed.uri {
          let dedupKey = URL(string: uriString)?.standardizedFileURL.absoluteString ?? uriString
          if let token = pendingTokenByDedupKey[dedupKey] {
            targetRecord = recordsByToken[token]
          } else {
            targetRecord = nil
          }
        } else {
          targetRecord = nil
        }
        guard let record = targetRecord, record.pendingRetained else { return }
        record.pendingRetained = false
        pendingOrder.removeAll { $0 == record.token }
        if pendingTokenByDedupKey[record.dedupKey] == record.token {
          pendingTokenByDedupKey.removeValue(forKey: record.dedupKey)
        }
        cleanupIfUnreferencedLocked(record)
      }
      result(nil)

    case "readFile":
      let parsed = Self.extractTokenAndURI(from: call.arguments)
      let plan: ReadPlan = stateQueue.sync {
        guard generation == bindingGeneration else { return .staleBinding }
        if let token = parsed.token, let record = recordsByToken[token] {
          record.activeReaders += 1
          return .managed(record)
        }
        guard let uriString = parsed.uri,
              let url = URL(string: uriString),
              url.isFileURL,
              url.pathExtension.lowercased() == "fluxplugin",
              url.query == nil,
              url.fragment == nil else {
          return .invalidURI
        }
        if parsed.token == nil {
          let dedupKey = url.standardizedFileURL.absoluteString
          if let token = pendingTokenByDedupKey[dedupKey],
             let record = recordsByToken[token] {
            record.activeReaders += 1
            return .managed(record)
          }
        }
        // 无登记记录的兼容读取：保留局部 start + defer stop，start==false 的沙盒内 URL 仍允许尝试读。
        let localScoped = url.startAccessingSecurityScopedResource()
        return .adHoc(url: url, scoped: localScoped)
      }

      switch plan {
      case .staleBinding:
        result(FlutterError(code: "plugin_file_read", message: "Plugin file handler detached", details: nil))
      case .invalidURI:
        result(FlutterError(code: "invalid_uri", message: "Invalid plugin file URI", details: nil))
      case .managed(let record):
        readFileBytes(from: record.originalURL, result: result) { [weak self] in
          self?.stateQueue.async {
            guard let self else { return }
            record.activeReaders = max(0, record.activeReaders - 1)
            self.cleanupIfUnreferencedLocked(record)
          }
        }
      case .adHoc(let url, let scoped):
        readFileBytes(from: url, result: result) {
          if scoped {
            url.stopAccessingSecurityScopedResource()
          }
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func readFileBytes(
    from url: URL,
    result: @escaping FlutterResult,
    onFinished: @escaping () -> Void
  ) {
    let limit = maxBytes
    readerQueue.async {
      defer { onFinished() }
      do {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: min(8192, limit + 1 - bytes.count)), !chunk.isEmpty {
          bytes.append(chunk)
          if bytes.count > limit {
            DispatchQueue.main.async {
              result(FlutterError(code: "plugin_file_size", message: "Plugin file exceeds 2 MiB", details: nil))
            }
            return
          }
        }
        let payload = FlutterStandardTypedData(bytes: bytes)
        DispatchQueue.main.async { result(payload) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "plugin_file_read", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
}

#if os(iOS)
private final class PluginFileLifecycleBridge: NSObject, FlutterPlugin {
  private let generation: UInt64

  init(generation: UInt64) {
    self.generation = generation
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    // 由 PluginFileHandler.register(registrar:) 显式发布，不走自动注册。
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    PluginFileHandler.shared.detach(forGeneration: generation)
  }
}
#endif
