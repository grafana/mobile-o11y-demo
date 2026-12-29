#if canImport(UIKit) && !os(watchOS)
  import OpenTelemetrySdk
  import PersistenceExporter
  import UIKit
  import XCTest

  @testable import GrafanaOpenTelemetryIOS

  final class GrafanaOtelBackgroundFlushTests: XCTestCase {
    func testFlushesOnceWhenTheAppEntersTheBackground() {
      let center = NotificationCenter()
      let flushed = expectation(description: "flushed")
      let flush = GrafanaOtelBackgroundFlush(notificationCenter: center) { flushed.fulfill() }

      center.post(name: UIApplication.willResignActiveNotification, object: nil)
      center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

      wait(for: [flushed], timeout: 2)
      withExtendedLifetime(flush) {}
    }

    /// Records what happened, in order, from any thread.
    private final class Steps: @unchecked Sendable {
      private let lock = NSLock()
      private var _steps: [String] = []
      var steps: [String] { lock.withLock { _steps } }
      func append(_ step: String) { lock.withLock { _steps.append(step) } }
    }

    @MainActor func testAsksForTimeInsideTheNotificationAndFlushesAfterItsObservers() {
      let center = NotificationCenter()
      let steps = Steps()
      let ended = expectation(description: "task ended")
      let flush = GrafanaOtelBackgroundFlush(
        notificationCenter: center,
        beginTask: {
          steps.append("begin task")
          return {
            steps.append("end task")
            ended.fulfill()
          }
        },
        flush: { steps.append("flush") }
      )
      // Like the lifecycle instrumentation, which records `background` in the same notification. It
      // takes a moment, so a flush started during the notification would run first.
      let lifecycle = center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
      ) { _ in
        Thread.sleep(forTimeInterval: 0.1)
        steps.append("lifecycle event")
      }
      defer { center.removeObserver(lifecycle) }

      center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
      XCTAssertEqual(steps.steps, ["begin task", "lifecycle event"])

      wait(for: [ended], timeout: 2)
      XCTAssertEqual(steps.steps, ["begin task", "lifecycle event", "flush", "end task"])
      withExtendedLifetime(flush) {}
    }

    func testDoesNotFlushOnOtherNotifications() {
      let center = NotificationCenter()
      let flushed = expectation(description: "flushed")
      flushed.isInverted = true
      let flush = GrafanaOtelBackgroundFlush(notificationCenter: center) { flushed.fulfill() }

      center.post(name: UIApplication.willResignActiveNotification, object: nil)
      center.post(name: UIApplication.willEnterForegroundNotification, object: nil)

      wait(for: [flushed], timeout: 0.5)
      withExtendedLifetime(flush) {}
    }

    /// After `shutdown()`, going to the background must not send anything.
    ///
    /// A batch whose send failed stays on disk, and the disk queue's flush ignores the export gate
    /// that `shutdown()` closes, so a background flush after shutdown would send it again.
    func testShutdownStopsTheBackgroundFlush() throws {
      let center = NotificationCenter()
      let network = FailingLogRecordExporter()
      let runtime = try makeRuntimeWithOneLog(center: center, network: network)

      runtime.shutdown(timeout: 1)
      XCTAssertEqual(network.attempts, 1, "shutdown sends the batch once, and the send fails")

      let retried = expectation(description: "retried after shutdown")
      retried.isInverted = true
      network.onAttempt = { retried.fulfill() }
      center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

      wait(for: [retried], timeout: 1)
      XCTAssertEqual(network.attempts, 1)
    }

    /// The same for a flush the notification queued before `shutdown()` and that starts after it.
    func testShutdownStopsABackgroundFlushAlreadyQueued() throws {
      let center = NotificationCenter()
      let network = FailingLogRecordExporter()
      let runtime = try makeRuntimeWithOneLog(center: center, network: network)

      // Posted on the main thread, so the flush waits for the next main-queue pass.
      center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
      runtime.shutdown(timeout: 1)
      XCTAssertEqual(network.attempts, 1, "shutdown sends the batch once, and the send fails")

      let retried = expectation(description: "retried after shutdown")
      retried.isInverted = true
      network.onAttempt = { retried.fulfill() }

      // Waiting runs the main queue, which starts the queued flush.
      wait(for: [retried], timeout: 1)
      XCTAssertEqual(network.attempts, 1)
    }

    /// A runtime over a disk queue that holds one log, in front of an exporter that fails.
    private func makeRuntimeWithOneLog(
      center: NotificationCenter,
      network: FailingLogRecordExporter
    ) throws -> GrafanaOtelRuntime {
      let storageURL = FileManager.default.temporaryDirectory.appendingPathComponent(
        "grafana-otel-background-flush-\(UUID().uuidString)", isDirectory: true
      )
      try FileManager.default.createDirectory(at: storageURL, withIntermediateDirectories: true)
      addTeardownBlock { try? FileManager.default.removeItem(at: storageURL) }

      let buffer = GrafanaOtelDiskBuffer()
      let queue = PersistenceLogExporterDecorator(
        logRecordExporter: network,
        storageURL: storageURL,
        exportCondition: buffer.exportCondition
      )
      buffer.adopt(logQueue: queue)
      let processor = BatchLogRecordProcessor(logRecordExporter: queue)
      let runtime = GrafanaOtelRuntime(
        tracerProvider: TracerProviderBuilder().build(),
        loggerProvider: LoggerProviderBuilder().with(processors: [processor]).build(),
        flushableLogRecordProcessors: [processor],
        retainedInstrumentations: [],
        diskBuffer: buffer,
        redirectGuard: GrafanaOtelRedirectGuard(firstPartyHosts: [], propagationFields: []),
        notificationCenter: center
      )
      runtime.loggerProvider.loggerBuilder(instrumentationScopeName: "background-flush-test")
        .build()
        .logRecordBuilder()
        .setBody(.string("rejected"))
        .emit()
      return runtime
    }

    /// Fails every send, like a collector answering 503.
    private final class FailingLogRecordExporter: LogRecordExporter, @unchecked Sendable {
      private let lock = NSLock()
      private var _attempts = 0
      private var _onAttempt: (() -> Void)?
      var attempts: Int { lock.withLock { _attempts } }
      var onAttempt: (() -> Void)? {
        get { lock.withLock { _onAttempt } }
        set { lock.withLock { _onAttempt = newValue } }
      }

      func export(logRecords: [ReadableLogRecord], explicitTimeout: TimeInterval?) -> ExportResult {
        lock.withLock { _attempts += 1 }
        onAttempt?()
        return .failure
      }

      func shutdown(explicitTimeout: TimeInterval?) {}
      func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult { .success }
    }
  }
#endif
