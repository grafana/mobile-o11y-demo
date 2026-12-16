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
