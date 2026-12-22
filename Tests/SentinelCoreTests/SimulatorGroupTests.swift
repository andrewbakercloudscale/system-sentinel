import XCTest
@testable import SentinelCore

final class SimulatorGroupTests: XCTestCase {
    func testSimulatorProcessesAreRecognised() {
        XCTAssertTrue(LoadFamily.isSimulator("/private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS.SimulatorRuntime-v24/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 27.3.simruntime/Contents/Resources/RuntimeRoot/System/Library/CoreServices/SpringBoard.app/SpringBoard"))
        XCTAssertTrue(LoadFamily.isSimulator("/Users/x/Library/Developer/CoreSimulator/Devices/B020CD25/data/Containers/Bundle/Application/1234/Allowance.app/Allowance"))
        XCTAssertTrue(LoadFamily.isSimulator("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/bin/simdiskimaged"))
        XCTAssertTrue(LoadFamily.isSimulator("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"))
        XCTAssertFalse(LoadFamily.isSimulator("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"))
        XCTAssertFalse(LoadFamily.isSimulator("/Applications/Xcode.app/Contents/MacOS/Xcode"))
    }
}
