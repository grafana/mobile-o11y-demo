#if canImport(UIKit) && !os(watchOS)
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
  }
#endif
