import AVFoundation
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

/// 媒体转码通道(音视频压缩到站点 4MB 上限的 Apple 腿):
/// AVAssetReader/Writer,H264(VideoToolbox 硬编)+ AAC,码率精确可控。
/// 与 Dart 侧 MediaTranscoder(com.fluxdo/media_transcode)协议对应。
/// 支持不同 taskId 按 FIFO 排队、独立 cancel 与 progress 查询。
///
/// 本文件 iOS / macOS 各放一份(内容相同,条件编译 import),改动需同步。
class MediaTranscodeHandler: NSObject {
  static let shared = MediaTranscodeHandler()

  private var channel: FlutterMethodChannel?
  private let probeQueue = DispatchQueue(label: "com.fluxdo.media-transcode-probe")
  /// 当前正在执行的转码任务与 FIFO 排队任务，仅在主线程读写。
  private var activeTask: TranscodeTask?
  private var queuedTasks: [TranscodeTask] = []

  func register(messenger: FlutterBinaryMessenger) {
    channel?.setMethodCallHandler(nil)
    let channel = FlutterMethodChannel(
      name: "com.fluxdo/media_transcode",
      binaryMessenger: messenger
    )
    self.channel = channel
    channel.setMethodCallHandler { [weak self] (call, result) in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "probe":
        guard let path = call.arguments as? String else {
          result(nil)
          return
        }
        self.probe(path: path, result: result)
      case "transcode":
        guard let args = call.arguments as? [String: Any] else {
          result(FlutterError(code: "ARGS", message: "参数缺失", details: nil))
          return
        }
        self.enqueueTranscode(args: args, result: result)
      case "progress":
        let requestedTaskId = Self.extractTaskId(from: call.arguments)
        guard let task = self.activeTask else {
          result(0.0)
          return
        }
        if let requestedTaskId {
          result(requestedTaskId == task.taskId ? task.currentProgress() : 0.0)
          return
        }
        result(task.currentProgress())
      case "cancel":
        self.handleCancel(arguments: call.arguments)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func extractTaskId(from arguments: Any?) -> String? {
    if let raw = arguments as? String {
      return raw.isEmpty ? nil : raw
    }
    if let dict = arguments as? [String: Any], let raw = dict["taskId"] as? String {
      return raw.isEmpty ? nil : raw
    }
    return nil
  }

  // MARK: - probe

  private func probe(path: String, result: @escaping FlutterResult) {
    probeQueue.async {
      let asset = AVURLAsset(url: URL(fileURLWithPath: path))
      let seconds = CMTimeGetSeconds(asset.duration)
      guard seconds.isFinite, seconds > 0 else {
        DispatchQueue.main.async { result(nil) }
        return
      }
      let audioTrack = asset.tracks(withMediaType: .audio).first
      let videoTrack = asset.tracks(withMediaType: .video).first
      var out: [String: Any] = [
        "durationMs": Int(seconds * 1000),
        "hasVideo": videoTrack != nil,
        "hasAudio": audioTrack != nil,
      ]
      if let description = audioTrack?.formatDescriptions.first {
        let format = description as! CMAudioFormatDescription
        if let audio = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
          out["audioChannels"] = Int(audio.pointee.mChannelsPerFrame)
          out["audioSampleRate"] = Int(audio.pointee.mSampleRate)
        }
      }
      if let v = videoTrack {
        out["fps"] = Double(v.nominalFrameRate)
        let size = v.naturalSize.applying(v.preferredTransform)
        out["width"] = Int(abs(size.width))
        out["height"] = Int(abs(size.height))
      }
      DispatchQueue.main.async { result(out) }
    }
  }

  // MARK: - transcode

  private func enqueueTranscode(args: [String: Any], result: @escaping FlutterResult) {
    guard let inputPath = args["input"] as? String, !inputPath.isEmpty,
          let outputPath = args["output"] as? String, !outputPath.isEmpty else {
      result(FlutterError(code: "ARGS", message: "input/output 缺失", details: nil))
      return
    }
    let inputURL = URL(fileURLWithPath: inputPath)
    let finalOutputURL = URL(fileURLWithPath: outputPath)
    if inputURL.standardizedFileURL == finalOutputURL.standardizedFileURL {
      result(FlutterError(code: "ARGS", message: "输入与输出路径不能相同", details: nil))
      return
    }

    let rawTaskId = args["taskId"] as? String
    let taskId = (rawTaskId?.isEmpty == false) ? rawTaskId : nil

    if let taskId {
      let duplicateActive = activeTask?.taskId == taskId
      let duplicateQueued = queuedTasks.contains(where: { $0.taskId == taskId })
      if duplicateActive || duplicateQueued {
        result(FlutterError(code: "BUSY", message: "相同 taskId 转码任务已在进行中", details: nil))
        return
      }
    }

    let task = TranscodeTask(
      taskId: taskId,
      inputURL: inputURL,
      finalOutputURL: finalOutputURL,
      args: args,
      result: result
    )

    if activeTask == nil {
      startTask(task)
    } else {
      queuedTasks.append(task)
    }
  }

  private func startTask(_ task: TranscodeTask) {
    activeTask = task
    task.start { [weak self, weak task] in
      guard let self else { return }
      if let task, self.activeTask === task {
        self.activeTask = nil
      }
      self.startNextQueuedTaskIfNeeded()
    }
  }

  private func startNextQueuedTaskIfNeeded() {
    guard activeTask == nil, !queuedTasks.isEmpty else { return }
    let next = queuedTasks.removeFirst()
    startTask(next)
  }

  private func handleCancel(arguments: Any?) {
    let requestedTaskId = Self.extractTaskId(from: arguments)
    if let requestedTaskId {
      if let task = activeTask, task.taskId == requestedTaskId {
        task.cancel()
        return
      }
      if let index = queuedTasks.firstIndex(where: { $0.taskId == requestedTaskId }) {
        let queued = queuedTasks.remove(at: index)
        queued.cancelWhileQueued()
      }
      return
    }
    // 无参 cancel 兼容旧单任务语义：仅取消当前正在运行的任务，不误杀其他排队任务。
    activeTask?.cancel()
  }
}

private struct TranscodeError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// 单次转码任务的独立状态与生命周期管理。
private final class TranscodeTask {
  private enum Phase {
    case queued
    case settingUp
    case pumping
    case finishing
    case completed
  }

  private enum PumpStep {
    case continued
    case cancelled
    case eof
    case readFailed
    case appendFailed
  }

  private final class TrackPump {
    let input: AVAssetWriterInput
    let output: AVAssetReaderOutput
    let drivesProgress: Bool
    let queue: DispatchQueue
    private let group: DispatchGroup
    /// 仅在 self.queue 上读写，保证每个 enter 精确 leave 一次。
    private var _finished = false

    init(
      label: String,
      input: AVAssetWriterInput,
      output: AVAssetReaderOutput,
      drivesProgress: Bool,
      group: DispatchGroup
    ) {
      self.input = input
      self.output = output
      self.drivesProgress = drivesProgress
      self.queue = DispatchQueue(label: label)
      self.group = group
    }

    var isFinished: Bool { _finished }

    /// 必须在 self.queue 上调用；幂等保证最多 leave 一次。
    func finishOnce(markInputFinished: Bool) {
      guard !_finished else { return }
      _finished = true
      if markInputFinished {
        input.markAsFinished()
      }
      group.leave()
    }
  }

  let taskId: String?
  private let inputURL: URL
  private let finalOutputURL: URL
  private let args: [String: Any]
  private let setupQueue = DispatchQueue(label: "com.fluxdo.media-transcode-setup")
  private let finishQueue = DispatchQueue(label: "com.fluxdo.media-transcode-finish")
  private let monitorQueue = DispatchQueue(label: "com.fluxdo.media-transcode-monitor")

  private enum TerminalCause {
    case userCancelled
    case failed(Error)
  }

  private let stateLock = NSLock()
  private var _phase: Phase = .queued
  /// 首次终止原因一旦锁定便不可被后续事件（如内部 cancelReading() 引发的 reader.status == .cancelled）覆盖。
  private var _terminalCause: TerminalCause?
  private var _stopRequested = false
  private var _pumpsRegistered = false
  private var _progress: Double = 0
  private var _reader: AVAssetReader?
  private var _writer: AVAssetWriter?
  private var _pumps: [TrackPump] = []
  private var _setupGuardGroup: DispatchGroup?
  private var _setupGuardLeft = false
  private var _writerStatusObservation: NSKeyValueObservation?
  private var _readerStatusObservation: NSKeyValueObservation?
  private var _monitorTimer: DispatchSourceTimer?
  private var _result: FlutterResult?
  private var _onFinished: (() -> Void)?

  init(
    taskId: String?,
    inputURL: URL,
    finalOutputURL: URL,
    args: [String: Any],
    result: @escaping FlutterResult
  ) {
    self.taskId = taskId
    self.inputURL = inputURL
    self.finalOutputURL = finalOutputURL
    self.args = args
    self._result = result
  }

  func currentProgress() -> Double {
    stateLock.lock()
    let value = _progress
    stateLock.unlock()
    return value
  }

  /// 任务尚未启动（仍在 FIFO 队列中）时被独立取消：直接回复 false，绝不影响当前活动任务。
  func cancelWhileQueued() {
    stateLock.lock()
    guard _phase == .queued else {
      stateLock.unlock()
      cancel()
      return
    }
    if _terminalCause == nil {
      _terminalCause = .userCancelled
    }
    _stopRequested = true
    _phase = .completed
    let reply = _result
    _result = nil
    _onFinished = nil
    stateLock.unlock()

    reply?(false)
  }

  func cancel() {
    requestUserCancel()
  }

  func start(onFinished: @escaping () -> Void) {
    stateLock.lock()
    if _phase == .completed {
      stateLock.unlock()
      DispatchQueue.main.async { onFinished() }
      return
    }
    _phase = .settingUp
    _onFinished = onFinished
    stateLock.unlock()

    setupQueue.async { [weak self] in
      self?.setupAndRun()
    }
  }

  private var isUserCancelled: Bool {
    stateLock.lock()
    let value: Bool
    if case .userCancelled = _terminalCause {
      value = true
    } else {
      value = false
    }
    stateLock.unlock()
    return value
  }

  private var shouldStop: Bool {
    stateLock.lock()
    let value = _stopRequested || _terminalCause != nil
    stateLock.unlock()
    return value
  }

  private func updateProgress(_ ratio: Double) {
    stateLock.lock()
    let clamped = min(1.0, max(0.0, ratio))
    if clamped > _progress {
      _progress = clamped
    }
    stateLock.unlock()
  }

  private func setProgressCompleted() {
    stateLock.lock()
    _progress = 1.0
    stateLock.unlock()
  }

  private func leaveSetupGuardOnce() {
    let group: DispatchGroup?
    stateLock.lock()
    if !_setupGuardLeft, let pendingGroup = _setupGuardGroup {
      _setupGuardLeft = true
      _setupGuardGroup = nil
      group = pendingGroup
    } else {
      group = nil
    }
    stateLock.unlock()
    group?.leave()
  }

  /// 安装独立于 readiness 回调的状态监控（KVO + 轻量定时器），
  /// 防止 writer 在输入背压期异步进入 .failed/.cancelled 导致 DispatchGroup 永久挂死。
  private func startStatusMonitoring(reader: AVAssetReader, writer: AVAssetWriter) {
    stateLock.lock()
    guard _phase == .pumping else {
      stateLock.unlock()
      return
    }
    let writerObs = writer.observe(\.status, options: [.new]) { [weak self] observedWriter, _ in
      guard let self else { return }
      let status = observedWriter.status
      if status == .failed {
        self.handleObservedFailure(observedWriter.error ?? TranscodeError(message: "写出失败"))
      } else if status == .cancelled {
        self.handleObservedInternalCancellation(
          fallbackError: observedWriter.error ?? TranscodeError(message: "写出被中断")
        )
      }
    }
    let readerObs = reader.observe(\.status, options: [.new]) { [weak self] observedReader, _ in
      guard let self else { return }
      let status = observedReader.status
      if status == .failed {
        self.handleObservedFailure(observedReader.error ?? TranscodeError(message: "读取失败"))
      } else if status == .cancelled {
        self.handleObservedInternalCancellation(
          fallbackError: observedReader.error ?? TranscodeError(message: "读取被中断")
        )
      }
    }
    let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
    timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
    timer.setEventHandler { [weak self, weak reader, weak writer] in
      guard let self else { return }
      if let writer {
        let status = writer.status
        if status == .failed {
          self.handleObservedFailure(writer.error ?? TranscodeError(message: "写出失败"))
          return
        }
        if status == .cancelled {
          self.handleObservedInternalCancellation(
            fallbackError: writer.error ?? TranscodeError(message: "写出被中断")
          )
          return
        }
      }
      if let reader {
        let status = reader.status
        if status == .failed {
          self.handleObservedFailure(reader.error ?? TranscodeError(message: "读取失败"))
        } else if status == .cancelled {
          self.handleObservedInternalCancellation(
            fallbackError: reader.error ?? TranscodeError(message: "读取被中断")
          )
        }
      }
    }
    _writerStatusObservation = writerObs
    _readerStatusObservation = readerObs
    _monitorTimer = timer
    // 在持有 stateLock 期间完成 resume()，确保 stopStatusMonitoring() 绝不会 cancel 挂起态的 DispatchSourceTimer。
    timer.resume()
    stateLock.unlock()
  }

  private func stopStatusMonitoring() {
    let writerObs: NSKeyValueObservation?
    let readerObs: NSKeyValueObservation?
    let timer: DispatchSourceTimer?

    stateLock.lock()
    writerObs = _writerStatusObservation
    readerObs = _readerStatusObservation
    timer = _monitorTimer
    _writerStatusObservation = nil
    _readerStatusObservation = nil
    _monitorTimer = nil
    stateLock.unlock()

    writerObs?.invalidate()
    readerObs?.invalidate()
    timer?.cancel()
  }

  private func handleObservedFailure(_ error: Error) {
    stateLock.lock()
    let inPumping = (_phase == .pumping)
    stateLock.unlock()
    guard inPumping else { return }
    requestFailure(error)
  }

  /// 观测到 reader/writer 变为 .cancelled：绝不置位 userCancelled 覆写已有编码错误；
  /// 若尚无首因（系统异常中断）则锁定为失败，确保准确上报 TRANSCODE 错误。
  private func handleObservedInternalCancellation(fallbackError: Error) {
    let pumpsToStop: [TrackPump]
    let readerToCancel: AVAssetReader?
    let shouldDispatchToPumps: Bool

    stateLock.lock()
    guard _phase == .pumping else {
      stateLock.unlock()
      return
    }
    if _terminalCause == nil {
      _terminalCause = .failed(fallbackError)
    }
    _stopRequested = true
    pumpsToStop = _pumps
    readerToCancel = _reader
    shouldDispatchToPumps = (_pumpsRegistered && !pumpsToStop.isEmpty)
    stateLock.unlock()

    if shouldDispatchToPumps {
      readerToCancel?.cancelReading()
      dispatchStopToPumps(pumpsToStop)
    }
  }

  /// 外部主动取消；仅当尚无首因时锁定为 userCancelled，绝不覆盖先发生的编码错误。
  private func requestUserCancel() {
    let pumpsToStop: [TrackPump]
    let readerToCancel: AVAssetReader?
    let shouldDispatchToPumps: Bool

    stateLock.lock()
    if _terminalCause == nil {
      _terminalCause = .userCancelled
    }
    _stopRequested = true
    pumpsToStop = _pumps
    readerToCancel = _reader
    shouldDispatchToPumps = (_phase == .pumping && _pumpsRegistered && !pumpsToStop.isEmpty)
    stateLock.unlock()

    if shouldDispatchToPumps {
      readerToCancel?.cancelReading()
      dispatchStopToPumps(pumpsToStop)
    }
  }

  /// 编码/读取首次失败；锁定失败原因并主动终止全部已注册轨道泵。
  private func requestFailure(_ error: Error) {
    let pumpsToStop: [TrackPump]
    let readerToCancel: AVAssetReader?
    let shouldDispatchToPumps: Bool

    stateLock.lock()
    if _terminalCause == nil {
      _terminalCause = .failed(error)
    }
    _stopRequested = true
    pumpsToStop = _pumps
    readerToCancel = _reader
    shouldDispatchToPumps = (_phase == .pumping && _pumpsRegistered && !pumpsToStop.isEmpty)
    stateLock.unlock()

    if shouldDispatchToPumps {
      // 取消 reader 以唤醒任何阻塞在 copyNextSampleBuffer() 中的轨道；
      // 由此引发的 reader.status == .cancelled 不会覆盖已锁定的 _terminalCause。
      readerToCancel?.cancelReading()
      dispatchStopToPumps(pumpsToStop)
    }
  }

  private func dispatchStopToPumps(_ pumps: [TrackPump]) {
    for pump in pumps {
      pump.queue.async {
        // 终止路径随后会调用 writer.cancelWriting()，不调用 markAsFinished()，仅幂等 leave 平衡 DispatchGroup。
        pump.finishOnce(markInputFinished: false)
      }
    }
  }

  private func completeOnce(_ payload: Any?) {
    stopStatusMonitoring()

    let reply: FlutterResult?
    let finishedCallback: (() -> Void)?
    stateLock.lock()
    _phase = .completed
    reply = _result
    finishedCallback = _onFinished
    _result = nil
    _onFinished = nil
    _reader = nil
    _writer = nil
    _pumps = []
    _pumpsRegistered = false
    _setupGuardGroup = nil
    _setupGuardLeft = true
    stateLock.unlock()

    guard reply != nil || finishedCallback != nil else { return }
    DispatchQueue.main.async {
      reply?(payload)
      finishedCallback?()
    }
  }

  private func makeTranscodeError(_ error: Error) -> FlutterError {
    FlutterError(
      code: "TRANSCODE",
      message: error.localizedDescription,
      details: nil
    )
  }

  private func setupAndRun() {
    if shouldStop {
      completeOnce(false)
      return
    }

    let audioOnly = args["audioOnly"] as? Bool ?? false
    let audioBitrate = args["audioBitrate"] as? Int ?? 64000
    let videoBitrate = args["videoBitrate"] as? Int
    let videoCodec = args["videoCodec"] as? String ?? "h264"
    let maxHeight = args["maxHeight"] as? Int
    let fps = args["fps"] as? Int
    let sampleRate = args["audioSampleRate"] as? Int ?? 44100
    let channels = args["audioChannels"] as? Int ?? 2

    // 为本任务创建独占临时输出文件，不预删非本任务独占的输入或已有目标文件。
    let targetOutputURL = self.finalOutputURL
    let ext = audioOnly ? "m4a" : "mp4"
    let stagingURL = targetOutputURL
      .deletingLastPathComponent()
      .appendingPathComponent(".fluxdo_transcode_\(UUID().uuidString).\(ext)")

    let asset = AVURLAsset(url: inputURL)
    let durationSec = CMTimeGetSeconds(asset.duration)

    var createdReader: AVAssetReader?
    var createdWriter: AVAssetWriter?
    var readerStarted = false
    var writerStarted = false

    do {
      let reader = try AVAssetReader(asset: asset)
      createdReader = reader
      let writer = try AVAssetWriter(
        outputURL: stagingURL,
        fileType: audioOnly ? .m4a : .mp4
      )
      createdWriter = writer

      let group = DispatchGroup()
      var pumps: [TrackPump] = []

      // ---- 视频轨(缩放 + 转正 + 降帧 走 videoComposition)----
      if !audioOnly, let vTrack = asset.tracks(withMediaType: .video).first {
        let natural = vTrack.naturalSize.applying(vTrack.preferredTransform)
        let srcW = abs(natural.width)
        let srcH = abs(natural.height)
        guard srcW > 0, srcH > 0 else {
          throw TranscodeError(message: "视频尺寸无效")
        }
        var dstH = CGFloat(maxHeight ?? Int(srcH))
        if dstH > srcH { dstH = srcH } // 只缩不放
        let scale = dstH / srcH
        // 偶数对齐(H264 硬编要求)
        let dstWi = max(2, Int(srcW * scale / 2) * 2)
        let dstHi = max(2, Int(dstH / 2) * 2)

        let comp = AVMutableVideoComposition()
        comp.renderSize = CGSize(width: dstWi, height: dstHi)
        let frameRate = fps ?? Int(round(vTrack.nominalFrameRate > 0 ? vTrack.nominalFrameRate : 30))
        comp.frameDuration = CMTime(value: 1, timescale: Int32(max(1, frameRate)))

        // 竖拍视频经典坑:preferredTransform 转正后 bounding 原点偏移,
        // 必须归零再缩放,否则画面移出渲染区(黑屏)。
        let t = vTrack.preferredTransform
        let bounds = CGRect(origin: .zero, size: vTrack.naturalSize).applying(t)
        var normalized = t
        normalized.tx -= bounds.origin.x
        normalized.ty -= bounds.origin.y
        let finalTransform = normalized.concatenating(
          CGAffineTransform(scaleX: scale, y: scale)
        )

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)
        layer.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layer]
        comp.instructions = [instruction]

        let vOut = AVAssetReaderVideoCompositionOutput(
          videoTracks: [vTrack],
          videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String:
              kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
          ]
        )
        vOut.videoComposition = comp
        guard reader.canAdd(vOut) else {
          throw TranscodeError(message: "无法读取视频轨")
        }
        reader.add(vOut)

        // HEVC:AVAssetWriter 产物即 Safari 要求的 hvc1 tag;profile
        // 留系统默认(Main 自动)。老设备(无 HEVC 硬编)writer 会在
        // startWriting/append 阶段失败 → 上层策略回退 H264 档。
        let useHevc = videoCodec == "hevc"
        var compression: [String: Any] = [
          AVVideoAverageBitRateKey: videoBitrate ?? 500_000
        ]
        if !useHevc {
          compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264MainAutoLevel
        }
        let vSettings: [String: Any] = [
          AVVideoCodecKey: useHevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
          AVVideoWidthKey: dstWi,
          AVVideoHeightKey: dstHi,
          AVVideoCompressionPropertiesKey: compression,
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(vIn) else {
          throw TranscodeError(message: "无法写入视频轨")
        }
        writer.add(vIn)
        pumps.append(TrackPump(
          label: "com.fluxdo.transcode-pump.video",
          input: vIn,
          output: vOut,
          drivesProgress: true,
          group: group
        ))
      }

      // ---- 音频轨 ----
      let audioTracks = asset.tracks(withMediaType: .audio)
      if !audioTracks.isEmpty {
        let aOut = AVAssetReaderAudioMixOutput(
          audioTracks: audioTracks,
          audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM]
        )
        guard reader.canAdd(aOut) else {
          throw TranscodeError(message: "无法读取音频轨")
        }
        reader.add(aOut)

        let aSettings: [String: Any] = [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVNumberOfChannelsKey: channels,
          AVSampleRateKey: sampleRate,
          AVEncoderBitRateKey: audioBitrate,
        ]
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
        aIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(aIn) else {
          throw TranscodeError(message: "无法写入音频轨")
        }
        writer.add(aIn)
        // 纯音频时音频轨承担进度上报
        pumps.append(TrackPump(
          label: "com.fluxdo.transcode-pump.audio",
          input: aIn,
          output: aOut,
          drivesProgress: audioOnly,
          group: group
        ))
      } else if audioOnly {
        throw TranscodeError(message: "文件不含音频轨")
      }

      guard !pumps.isEmpty else {
        throw TranscodeError(message: "文件不含可转码轨道")
      }

      if shouldStop {
        try? FileManager.default.removeItem(at: stagingURL)
        completeOnce(false)
        return
      }

      guard writer.startWriting() else {
        throw writer.error ?? TranscodeError(message: "writer 启动失败")
      }
      writerStarted = true

      guard reader.startReading() else {
        throw reader.error ?? TranscodeError(message: "reader 启动失败")
      }
      readerStarted = true

      if shouldStop {
        reader.cancelReading()
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: stagingURL)
        completeOnce(false)
        return
      }

      writer.startSession(atSourceTime: .zero)

      // 先持有 setupGuard 的 enter()，确保所有轨道完成 requestMediaDataWhenReady 注册前绝不会抢跑进入收尾。
      group.enter()
      for _ in pumps {
        group.enter()
      }

      stateLock.lock()
      _reader = reader
      _writer = writer
      _pumps = pumps
      _pumpsRegistered = false
      _setupGuardGroup = group
      _setupGuardLeft = false
      _phase = .pumping
      let cancelledBeforePump = _stopRequested || _terminalCause != nil
      stateLock.unlock()

      // 所有泵彻底退出且 setupGuard 释放后再停写与收尾；闭包内显式解包 self 并使用局部变量 targetOutputURL。
      group.notify(queue: finishQueue) { [weak self] in
        guard let self else {
          try? FileManager.default.removeItem(at: stagingURL)
          return
        }
        self.handleAllPumpsExited(
          reader: reader,
          writer: writer,
          stagingURL: stagingURL,
          finalOutputURL: targetOutputURL
        )
      }

      if cancelledBeforePump {
        reader.cancelReading()
        dispatchStopToPumps(pumps)
        leaveSetupGuardOnce()
        return
      }

      for pump in pumps {
        pump.input.requestMediaDataWhenReady(on: pump.queue) { [weak self, weak pump, weak reader, weak writer] in
          guard let pump, !pump.isFinished else { return }
          guard let self, let reader, let writer else {
            pump.finishOnce(markInputFinished: false)
            return
          }
          if self.shouldStop {
            pump.finishOnce(markInputFinished: false)
            return
          }
          if writer.status == .failed || reader.status == .failed {
            let terminalError: Error = writer.status == .failed
              ? (writer.error ?? TranscodeError(message: "写出失败"))
              : (reader.error ?? TranscodeError(message: "读取失败"))
            // 必须先锁定首因，再释放本轨 group.leave()，防止取消或收尾抢占首因。
            self.requestFailure(terminalError)
            pump.finishOnce(markInputFinished: false)
            return
          }
          if writer.status == .cancelled || reader.status == .cancelled {
            let fallbackError: Error = writer.status == .cancelled
              ? (writer.error ?? TranscodeError(message: "写出被中断"))
              : (reader.error ?? TranscodeError(message: "读取被中断"))
            self.handleObservedInternalCancellation(fallbackError: fallbackError)
            pump.finishOnce(markInputFinished: false)
            return
          }
          while pump.input.isReadyForMoreMediaData {
            if self.shouldStop {
              pump.finishOnce(markInputFinished: false)
              return
            }
            // autoreleasepool 放在 while 循环内部，每处理一个样本释放一次临时缓冲区。
            let step: PumpStep = autoreleasepool {
              if self.shouldStop {
                return .cancelled
              }
              guard let sample = pump.output.copyNextSampleBuffer() else {
                return reader.status == .failed ? .readFailed : .eof
              }
              if pump.drivesProgress, durationSec > 0 {
                let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
                if pts.isFinite {
                  self.updateProgress(pts / durationSec)
                }
              }
              if !pump.input.append(sample) {
                return .appendFailed
              }
              return .continued
            }
            switch step {
            case .continued:
              continue
            case .cancelled:
              pump.finishOnce(markInputFinished: false)
              return
            case .eof:
              if writer.status == .failed || reader.status == .failed {
                let terminalError: Error = writer.status == .failed
                  ? (writer.error ?? TranscodeError(message: "写出失败"))
                  : (reader.error ?? TranscodeError(message: "读取失败"))
                // 必须先锁定首因，再释放本轨 group.leave()，防止取消或收尾抢占首因。
                self.requestFailure(terminalError)
                pump.finishOnce(markInputFinished: false)
                return
              }
              if writer.status == .cancelled || reader.status == .cancelled {
                let fallbackError: Error = writer.status == .cancelled
                  ? (writer.error ?? TranscodeError(message: "写出被中断"))
                  : (reader.error ?? TranscodeError(message: "读取被中断"))
                self.handleObservedInternalCancellation(fallbackError: fallbackError)
                pump.finishOnce(markInputFinished: false)
                return
              }
              pump.finishOnce(markInputFinished: !self.shouldStop && writer.status == .writing)
              return
            case .readFailed:
              self.requestFailure(reader.error ?? TranscodeError(message: "读取失败"))
              pump.finishOnce(markInputFinished: false)
              return
            case .appendFailed:
              self.requestFailure(writer.error ?? TranscodeError(message: "写出失败"))
              pump.finishOnce(markInputFinished: false)
              return
            }
          }
        }
      }

      // 全部轨道完成 requestMediaDataWhenReady 注册后，才允许统一向各轨派发停止并开启状态监控，
      // 彻底杜绝注册中途对未注册轨道提前调用 markAsFinished()。
      stateLock.lock()
      _pumpsRegistered = true
      let stopPendingAfterRegistration = _stopRequested || _terminalCause != nil
      stateLock.unlock()

      if stopPendingAfterRegistration {
        reader.cancelReading()
        dispatchStopToPumps(pumps)
      } else if writer.status == .failed {
        requestFailure(writer.error ?? TranscodeError(message: "写出失败"))
      } else if reader.status == .failed {
        requestFailure(reader.error ?? TranscodeError(message: "读取失败"))
      } else if writer.status == .cancelled || reader.status == .cancelled {
        let fallbackError: Error = writer.status == .cancelled
          ? (writer.error ?? TranscodeError(message: "写出被中断"))
          : (reader.error ?? TranscodeError(message: "读取被中断"))
        handleObservedInternalCancellation(fallbackError: fallbackError)
      } else {
        startStatusMonitoring(reader: reader, writer: writer)
      }

      leaveSetupGuardOnce()
    } catch {
      // 清理资源前先锁定首次失败原因，防止并发取消在清理间隙覆写为 userCancelled。
      stateLock.lock()
      if _terminalCause == nil {
        _terminalCause = .failed(error)
      }
      _stopRequested = true
      let cause = _terminalCause
      stateLock.unlock()

      if readerStarted {
        createdReader?.cancelReading()
      }
      if writerStarted {
        createdWriter?.cancelWriting()
      }
      try? FileManager.default.removeItem(at: stagingURL)
      if case .userCancelled = cause {
        completeOnce(false)
      } else if case .failed(let lockedError) = cause {
        completeOnce(makeTranscodeError(lockedError))
      } else {
        completeOnce(makeTranscodeError(error))
      }
    }
  }

  private func handleAllPumpsExited(
    reader: AVAssetReader,
    writer: AVAssetWriter,
    stagingURL: URL,
    finalOutputURL: URL
  ) {
    stopStatusMonitoring()

    stateLock.lock()
    _pumps = []
    let cause = _terminalCause
    stateLock.unlock()

    if let cause {
      reader.cancelReading()
      if writer.status == .writing {
        writer.cancelWriting()
      }
      try? FileManager.default.removeItem(at: stagingURL)
      switch cause {
      case .userCancelled:
        completeOnce(false)
      case .failed(let error):
        completeOnce(makeTranscodeError(error))
      }
      return
    }

    if reader.status == .failed {
      if writer.status == .writing {
        writer.cancelWriting()
      }
      try? FileManager.default.removeItem(at: stagingURL)
      completeOnce(makeTranscodeError(reader.error ?? TranscodeError(message: "读取失败")))
      return
    }

    if writer.status == .failed {
      reader.cancelReading()
      try? FileManager.default.removeItem(at: stagingURL)
      completeOnce(makeTranscodeError(writer.error ?? TranscodeError(message: "写出失败")))
      return
    }

    stateLock.lock()
    if let lateCause = _terminalCause {
      stateLock.unlock()
      reader.cancelReading()
      if writer.status == .writing {
        writer.cancelWriting()
      }
      try? FileManager.default.removeItem(at: stagingURL)
      switch lateCause {
      case .userCancelled:
        completeOnce(false)
      case .failed(let error):
        completeOnce(makeTranscodeError(error))
      }
      return
    }
    _phase = .finishing
    stateLock.unlock()

    writer.finishWriting { [weak self] in
      guard let self else {
        try? FileManager.default.removeItem(at: stagingURL)
        return
      }
      self.finishQueue.async {
        self.handleFinishWritingCompleted(
          writer: writer,
          stagingURL: stagingURL,
          finalOutputURL: finalOutputURL
        )
      }
    }
  }

  private func handleFinishWritingCompleted(
    writer: AVAssetWriter,
    stagingURL: URL,
    finalOutputURL: URL
  ) {
    stateLock.lock()
    let cause = _terminalCause
    stateLock.unlock()

    if let cause {
      try? FileManager.default.removeItem(at: stagingURL)
      switch cause {
      case .userCancelled:
        completeOnce(false)
      case .failed(let error):
        completeOnce(makeTranscodeError(error))
      }
      return
    }

    guard writer.status == .completed else {
      try? FileManager.default.removeItem(at: stagingURL)
      completeOnce(makeTranscodeError(writer.error ?? TranscodeError(message: "写出失败")))
      return
    }

    do {
      if FileManager.default.fileExists(atPath: finalOutputURL.path) {
        _ = try FileManager.default.replaceItemAt(finalOutputURL, withItemAt: stagingURL)
      } else {
        try FileManager.default.moveItem(at: stagingURL, to: finalOutputURL)
      }
      setProgressCompleted()
      completeOnce(true)
    } catch {
      try? FileManager.default.removeItem(at: stagingURL)
      completeOnce(makeTranscodeError(error))
    }
  }
}
