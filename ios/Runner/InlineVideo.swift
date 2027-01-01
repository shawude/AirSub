import AVFoundation
import Flutter
import UIKit

/// AVFoundation decodes from local files. Keep a single current frame for
/// Flutter's raster thread. Registry calls always run on the main thread.
private final class FrameTexture: NSObject, FlutterTexture {
  private let lock = NSLock()
  private var frame: CVPixelBuffer?

  func replace(_ buffer: CVPixelBuffer?) {
    lock.lock()
    frame = buffer
    lock.unlock()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let frame else { return nil }
    return Unmanaged.passRetained(frame)
  }
}

final class InlineVideo: NSObject {
  private let registry: FlutterTextureRegistry
  private let channel: FlutterMethodChannel
  private let store: AirSubStore?
  private var player: AVPlayer?
  private var output: AVPlayerItemVideoOutput?
  private var display: CADisplayLink?
  private var texture: FrameTexture?
  private var textureID: Int64?
  private var opening: FlutterResult?
  private var status: NSKeyValueObservation?
  private var timeout: DispatchWorkItem?

  init(registrar: FlutterApplicationRegistrar, store: AirSubStore?) {
    self.registry = registrar.textures()
    self.store = store
    channel = FlutterMethodChannel(name: "airsub/video", binaryMessenger: registrar.messenger())
    super.init()
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else { reply(FlutterMethodNotImplemented); return }
      self.handle(call, reply: reply)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(inactive), name: UIApplication.willResignActiveNotification, object: nil)
  }

  func thumbnail(_ path: String, edge: Int, result: @escaping FlutterResult) {
    guard let store, let url = try? store.file(path, staging: true) else { result(nil); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let bytes: Data? = autoreleasepool {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let limit = CGFloat(min(1280, max(64, edge)))
        generator.maximumSize = CGSize(width: limit, height: limit)
        guard let cg = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.93)
      }
      DispatchQueue.main.async {
        if let bytes { result(FlutterStandardTypedData(bytes: bytes)) } else { result(nil) }
      }
    }
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    if call.method == "create" {
      guard let store, let path = args["path"] as? String,
            let url = try? store.videoFile(path) else {
        reply(FlutterError(code: "file", message: "视频文件不可用", details: nil))
        return
      }
      release()
      opening = reply
      let item = AVPlayerItem(url: url)
      let player = AVPlayer(playerItem: item)
      self.player = player
      player.allowsExternalPlayback = false
      player.actionAtItemEnd = .pause
      let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
      ])
      item.add(video)
      output = video
      NotificationCenter.default.addObserver(
        self, selector: #selector(ended(_:)), name: .AVPlayerItemDidPlayToEndTime, object: item)
      NotificationCenter.default.addObserver(
        self, selector: #selector(failed(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: item)
      let limit = DispatchWorkItem { [weak self, weak item] in
        guard let self, let item, self.player?.currentItem === item, self.opening != nil else { return }
        self.release()
      }
      timeout = limit
      DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: limit)
      status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
        DispatchQueue.main.async { self?.statusChanged(item) }
      }
      return
    }
    guard let id = (args["id"] as? NSNumber)?.int64Value,
          id == textureID, let player else { reply(false); return }
    switch call.method {
    case "dispose":
      release()
    case "pause":
      pause()
    case "replay", "play":
      if call.method == "replay" { player.seek(to: .zero) }
      if display == nil {
        let clock = CADisplayLink(target: self, selector: #selector(present(_:)))
        clock.preferredFramesPerSecond = 60
        clock.add(to: .main, forMode: .common)
        display = clock
      }
      player.play()
    default:
      reply(FlutterMethodNotImplemented)
      return
    }
    reply(true)
  }

  private func statusChanged(_ item: AVPlayerItem) {
    guard player?.currentItem === item else { return }
    if item.status == .failed { event("error"); release(); return }
    guard item.status == .readyToPlay, let reply = opening else { return }
    // Apply the track's rotation (notably iPhone portrait recordings) and
    // constrain the decoded surface instead of keeping full 4K BGRA frames.
    guard let track = item.asset.tracks(withMediaType: .video).first,
          item.duration.isNumeric, item.duration.seconds > 0 else { release(); return }
    let rect = CGRect(origin: .zero, size: track.naturalSize)
      .applying(track.preferredTransform).standardized
    let maximum = max(rect.width, rect.height)
    guard maximum.isFinite, maximum > 0 else { release(); return }
    let scale = min(1, 1280 / maximum)
    let size = CGSize(width: max(2, floor(rect.width * scale / 2) * 2),
                      height: max(2, floor(rect.height * scale / 2) * 2))
    if !track.preferredTransform.isIdentity || scale < 1 {
      let transform = track.preferredTransform
        .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
      let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
      layer.setTransform(transform, at: .zero)
      let instruction = AVMutableVideoCompositionInstruction()
      instruction.timeRange = CMTimeRange(start: .zero, duration: item.duration)
      instruction.layerInstructions = [layer]
      let composition = AVMutableVideoComposition()
      composition.renderSize = size
      let fps = track.nominalFrameRate
      let rate = fps.isFinite && fps > 0 ? min(60, max(1, fps.rounded())) : 30
      composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(rate))
      composition.instructions = [instruction]
      item.videoComposition = composition
    }
    let frames = FrameTexture()
    let id = AirSubRegisterTexture(registry, frames)
    guard id != 0 else { release(); return }
    opening = nil
    timeout?.cancel()
    timeout = nil
    texture = frames
    textureID = id
    reply(["id": id, "width": Int(size.width), "height": Int(size.height)])
  }

  @objc private func present(_ clock: CADisplayLink) {
    guard let id = textureID, let texture, let output else { return }
    let time = output.itemTime(forHostTime: clock.targetTimestamp)
    guard time.isValid, output.hasNewPixelBuffer(forItemTime: time),
          let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
    texture.replace(frame)
    registry.textureFrameAvailable(id)
  }

  private func pause() {
    display?.invalidate()
    display = nil
    player?.pause()
  }

  private func event(_ method: String) {
    pause()
    if let id = textureID { channel.invokeMethod(method, arguments: ["id": id]) }
  }

  @objc private func inactive() {
    if display != nil { event("paused") }
  }

  @objc private func ended(_ note: Notification) {
    guard let item = note.object as? AVPlayerItem else { return }
    DispatchQueue.main.async { [weak self] in
      if self?.player?.currentItem === item { self?.event("completed") }
    }
  }

  @objc private func failed(_ note: Notification) {
    guard let item = note.object as? AVPlayerItem else { return }
    DispatchQueue.main.async { [weak self] in
      if self?.player?.currentItem === item { self?.event("error"); self?.release() }
    }
  }

  private func release() {
    let pending = opening
    opening = nil
    pause()
    timeout?.cancel()
    timeout = nil
    status?.invalidate()
    status = nil
    if let item = player?.currentItem {
      NotificationCenter.default.removeObserver(self, name: nil, object: item)
      if let output { item.remove(output) }
    }
    player?.replaceCurrentItem(with: nil)
    player = nil
    output = nil
    if let id = textureID { registry.unregisterTexture(id) }
    textureID = nil
    texture?.replace(nil)
    texture = nil
    pending?(FlutterError(code: "video", message: "无法播放此视频", details: nil))
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    release()
  }
}
