#if canImport(UIKit) && !os(watchOS)
  import Foundation
  import UIKit

  /// Flushes telemetry when the app enters the background.
  ///
  /// Telemetry recorded just before the app goes to the background, such as a lifecycle
  /// `background` event, would wait for the next scheduled export, which a suspended or killed app
  /// never reaches, so it would arrive late or not at all. The runtime owns the exporters, so it
  /// flushes here: off the main thread, inside a background task that asks iOS for time to finish.
  /// The task begins inside the notification, since iOS can suspend the app before the main queue
  /// runs again. The flush starts on that next pass, after the notification's other observers, such
  /// as the lifecycle instrumentation, have recorded their telemetry. App extensions have no app
  /// lifecycle and are skipped.
  final class GrafanaOtelBackgroundFlush: @unchecked Sendable {
    /// The per-batch ceiling for the flush. iOS gives a background task about 30 seconds, and an
    /// OTLP batch can otherwise wait for the exporter's 10-second timeout.
    ///
    /// Applies to batches sent straight to the network, that is with disk buffering off. With it
    /// on, batches are sent from disk, and upstream sends those without a timeout, so each keeps
    /// the 10 seconds. See ``GrafanaOtelRuntime/forceFlush(timeout:)``.
    ///
    /// It also covers the wait for an export that is already running. If that one takes longer,
    /// upstream cancels this batch before it starts and drops it. Without a ceiling, a slow export
    /// could use up the time iOS gives instead.
    static let timeout: TimeInterval = 5

    /// Begins a background task and returns the call that ends it.
    typealias BeginTask = @MainActor () -> @MainActor () -> Void

    private let flush: @Sendable () -> Void
    private let beginTask: BeginTask
    private let notificationCenter: NotificationCenter
    private let queue = DispatchQueue(label: "com.grafana.opentelemetry.background-flush", qos: .utility)
    private var observer: NSObjectProtocol?

    init(
      notificationCenter: NotificationCenter = .default,
      beginTask: BeginTask? = nil,
      flush: @escaping @Sendable () -> Void
    ) {
      self.notificationCenter = notificationCenter
      self.beginTask = beginTask ?? {
        // `UIApplication.shared` is unavailable to extension-safe code, so it is looked up by name.
        // `#keyPath(UIApplication.shared)` would still reference it and warn in extension builds.
        let application = UIApplication.value(forKey: "sharedApplication") as? UIApplication
        let task = BackgroundTask(application: application)
        return { task.end() }
      }
      self.flush = flush
      guard Bundle.main.bundleURL.pathExtension != "appex" else { return }
      // No queue: the block runs inside the notification, which UIKit posts on the main thread.
      observer = notificationCenter.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: nil
      ) { [weak self] _ in
        if Thread.isMainThread {
          MainActor.assumeIsolated { self?.flushInBackgroundTask() }
        } else {
          Task { @MainActor in self?.flushInBackgroundTask() }
        }
      }
    }

    deinit {
      if let observer { notificationCenter.removeObserver(observer) }
    }

    @MainActor private func flushInBackgroundTask() {
      let endTask = beginTask()
      DispatchQueue.main.async { [queue, flush] in
        queue.async {
          flush()
          Task { @MainActor in endTask() }
        }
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
