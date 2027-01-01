import XCTest
@testable import DaylineCore

final class AppConfigurationTests: XCTestCase {
    func testProductionNeverReusesDevelopmentOrPreviewStore() {
        XCTAssertEqual(AppConfiguration.storeFilename(cloudEnabled: true, environment: "Development"), "Cloud.store")
        XCTAssertEqual(AppConfiguration.storeFilename(cloudEnabled: true, environment: "Production"), "Cloud-Production.store")
        XCTAssertEqual(AppConfiguration.storeFilename(cloudEnabled: false, environment: "Production"), "Preview.store")
    }
    func testUnexpandedSettingsDoNotBecomeContainerIdentifiers() {
        XCTAssertEqual(AppConfiguration.resolved("$(LIFEOS_CLOUD_CONTAINER)", fallback: "fallback"), "fallback")
        XCTAssertEqual(AppConfiguration.resolved("  ", fallback: "fallback"), "fallback")
        XCTAssertEqual(AppConfiguration.resolved(nil, fallback: "fallback"), "fallback")
        XCTAssertEqual(AppConfiguration.resolved(" iCloud.com.example.Custom ", fallback: "fallback"), "iCloud.com.example.Custom")
    }
    #if os(macOS)
    func testCLIUsesTheForksBundleIdentifier() {
        let paths = LocalTransport.socketCandidates(home: "/Users/test", bundleIdentifier: "com.test.Custom")
        XCTAssertEqual(paths, [
            "/Users/test/Library/Containers/com.test.Custom/Data/.lifeos/cli.sock",
            "/Users/test/Library/Application Support/LifeOS-Personal/cli.sock"
        ])
        XCTAssertEqual(TaskLink.url("task:example").scheme, "lifeos-personal")
    }
    func testSignedAppSocketFitsDarwinPathLimit() {
        let paths = LocalTransport.socketCandidates(home: "/Users/exampleuser123", bundleIdentifier: "com.yourname.LifeOS.Personal")
        for path in paths { XCTAssertNoThrow(try LocalTransport.address(path)) }
    }
    #endif
}
