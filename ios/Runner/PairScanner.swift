import AVFoundation
import Flutter
import UIKit

final class PairScanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  private let camera = PairCamera()
  private lazy var preview = AVCaptureVideoPreviewLayer(session: camera.session)
  private let frame = UIView()
  private let label = UILabel()
  private var reply: FlutterResult?

  static func open(from presenter: UIViewController?, result: @escaping FlutterResult) {
    guard let presenter, presenter is FlutterViewController, !presenter.isBeingDismissed else {
      result(FlutterError(code: "busy", message: "请先关闭当前窗口", details: nil))
      return
    }
    let show: (Bool) -> Void = { [weak presenter] granted in
      DispatchQueue.main.async {
        guard granted else {
          result(FlutterError(code: "camera-denied", message: "请在系统设置中允许相机访问", details: nil))
          return
        }
        guard let presenter, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil else { result(nil); return }
        let scanner = PairScanner()
        scanner.reply = result
        scanner.modalPresentationStyle = .fullScreen
        presenter.present(scanner, animated: !UIAccessibility.isReduceMotionEnabled)
      }
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: show(true)
    case .notDetermined: AVCaptureDevice.requestAccess(for: .video, completionHandler: show)
    default: show(false)
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    preview.videoGravity = .resizeAspectFill
    view.layer.addSublayer(preview)
    frame.layer.cornerRadius = 24
    frame.layer.cornerCurve = .continuous
    frame.layer.borderWidth = 2
    frame.layer.borderColor = UIColor.white.withAlphaComponent(0.86).cgColor
    frame.isUserInteractionEnabled = false
    view.addSubview(frame)

    let cancel = UIButton(type: .system)
    var config = UIButton.Configuration.filled()
    config.title = "取消"
    config.cornerStyle = .capsule
    config.baseForegroundColor = .white
    config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.62)
    cancel.configuration = config
    cancel.addTarget(self, action: #selector(close), for: .touchUpInside)
    cancel.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(cancel)

    label.text = "扫描电脑上同频的配对二维码"
    label.font = .preferredFont(forTextStyle: .callout)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textAlignment = .center
    label.textColor = .white
    label.layer.shadowColor = UIColor.black.cgColor
    label.layer.shadowOpacity = 0.9
    label.layer.shadowRadius = 4
    label.layer.shadowOffset = .zero
    label.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(label)
    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      cancel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
      cancel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
      cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
      label.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -28),
      label.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
      label.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
    ])
    camera.start(delegate: self) { [weak self] in
      self?.finish(FlutterError(code: "camera", message: "相机不可用，可手动输入电脑地址", details: nil))
    }
  }

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    preview.frame = view.bounds
    let area = view.safeAreaLayoutGuide.layoutFrame
    let edge = min(326, area.width * 0.72, area.height * 0.54)
    frame.bounds = CGRect(x: 0, y: 0, width: edge, height: edge)
    frame.center = CGPoint(x: area.midX, y: area.midY)
    if let connection = preview.connection, connection.isVideoOrientationSupported,
       let orientation = view.window?.windowScene?.interfaceOrientation {
      switch orientation {
      case .landscapeRight: connection.videoOrientation = .landscapeRight
      case .landscapeLeft: connection.videoOrientation = .landscapeLeft
      case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
      default: connection.videoOrientation = .portrait
      }
    }
  }

  func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadata: [AVMetadataObject],
                      from connection: AVCaptureConnection) {
    for case let code as AVMetadataMachineReadableCodeObject in metadata {
      guard let value = code.stringValue else { continue }
      // Never follow a URL. Address, fingerprint and ticket validation stay
      // in the shared protocol, including confirmation on the computer.
      if value.utf8.count <= 150 && value.hasPrefix("airsub://pair/1/") {
        finish(value)
        return
      }
      label.text = "请扫描同频显示的配对二维码"
    }
  }

  @objc private func close() { finish(nil) }

  private func finish(_ value: Any?) {
    guard let reply else { return }
    self.reply = nil
    camera.stop()
    dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { reply(value) }
  }
}

/// Session start and stop can block. Serialize them away from the main actor
/// while delivering both scan results and presentation errors on the UI queue.
private final class PairCamera {
  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "dev.airsub.camera")

  func start(delegate: AVCaptureMetadataOutputObjectsDelegate,
             failure: @escaping () -> Void) {
    queue.async { [session, weak delegate] in
      guard let delegate else { return }
      func fail() { DispatchQueue.main.async { failure() } }
      guard let camera = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: camera),
            session.canAddInput(input) else { fail(); return }
      session.addInput(input)
      let codes = AVCaptureMetadataOutput()
      guard session.canAddOutput(codes) else { fail(); return }
      session.addOutput(codes)
      guard codes.availableMetadataObjectTypes.contains(.qr) else { fail(); return }
      codes.metadataObjectTypes = [.qr]
      codes.setMetadataObjectsDelegate(delegate, queue: .main)
      session.startRunning()
      if !session.isRunning { fail() }
    }
  }

  func stop() {
    queue.async { [session] in
      if session.isRunning { session.stopRunning() }
    }
  }
}
