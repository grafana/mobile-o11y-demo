#if canImport(UIKit) && !os(watchOS)
  import Foundation
  import UIKit

  /// Flushes telemetry when the app enters the background.
  ///
  /// Telemetry recorded just before the app goes to the background, such as a lifecycle
  /// `background` event, would wait for the next scheduled export, which a suspended or killed app
  /// never reaches, so it would arrive late or not at all. The runtime owns the exporters, so it
  /// flushes here: off the main thread, inside a background task that asks iOS for time to finish.
  /// App extensions have no app lifecycle and are skipped.
  final class GrafanaOtelBackgroundFlush: @unchecked Sendable {
    /// The per-batch ceiling for the flush. iOS gives a background task about 30 seconds, and an
    /// OTLP batch can otherwise wait for the exporter's 10-second timeout.
    static let timeout: TimeInterval = 5

    private let flush: @Sendable () -> Void
    private let notificationCenter: NotificationCenter
    private let queue = DispatchQueue(label: "com.grafana.opentelemetry.background-flush", qos: .utility)
    private var observer: NSObjectProtocol?

    init(notificationCenter: NotificationCenter = .default, flush: @escaping @Sendable () -> Void) {
      self.notificationCenter = notificationCenter
      self.flush = flush
      guard Bundle.main.bundleURL.pathExtension != "appex" else { return }
      observer = notificationCenter.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.flushInBackgroundTask() }
      }
    }

    deinit {
      if let observer { notificationCenter.removeObserver(observer) }
    }

    @MainActor private func flushInBackgroundTask() {
      // `UIApplication.shared` is unavailable to extension-safe code, so it is looked up.
      let application = UIApplication.value(forKeyPath: #keyPath(UIApplication.shared)) as? UIApplication
      let task = BackgroundTask(application: application)
      queue.async { [flush] in
        flush()
        Task { @MainActor in task.end() }
      }
    }
  }

  /// A `UIApplication` background task that ends once, on the main thread.
  private final class BackgroundTask: @unchecked Sendable {
    private let application: UIApplication?
    private var identifier = UIBackgroundTaskIdentifier.invalid

    @MainActor init(application: UIApplication?) {
      self.application = application
      identifier = application?.beginBackgroundTask(withName: "GrafanaOtelFlush") { [weak self] in
        MainActor.assumeIsolated { self?.end() }
      } ?? .invalid
    }

    @MainActor func end() {
      guard identifier != .invalid else { return }
      application?.endBackgroundTask(identifier)
      identifier = .invalid
    }
  }
#endif
