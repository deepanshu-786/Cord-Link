import XCTest
@testable import CordLink
final class OpticalRangeTests:XCTestCase {
    func testSliderClampsAndMaps() {
        let range=0.15...0.82
        XCTAssertEqual(OpticalRange.fraction(0.15,in:range),0)
        XCTAssertEqual(OpticalRange.fraction(0.82,in:range),1)
        XCTAssertEqual(OpticalRange.value(-1,in:range),0.15)
        XCTAssertEqual(OpticalRange.value(2,in:range),0.82,accuracy:0.000001)
        XCTAssertEqual(OpticalRange.value(0.5,in:range),0.485,accuracy:0.000001)
    }
}

extension OpticalRangeTests {
    func testSwitchTapSlideAndSnap() {
        XCTAssertTrue(OpticalDrag.toggleResult(initial:false,delta:0,travel:17))
        XCTAssertFalse(OpticalDrag.toggleResult(initial:true,delta:0,travel:17))
        XCTAssertTrue(OpticalDrag.toggleResult(initial:false,delta:14,travel:17))
        XCTAssertFalse(OpticalDrag.toggleResult(initial:true,delta:-14,travel:17))
        XCTAssertFalse(OpticalDrag.toggleResult(initial:false,delta:5,travel:17))
        XCTAssertTrue(OpticalDrag.toggleResult(initial:true,delta:-5,travel:17))
        XCTAssertEqual(OpticalDrag.position(initial:0,delta:30,step:60,count:2),0.5)
        XCTAssertEqual(OpticalDrag.target(position:0.5,count:2),1)
        XCTAssertEqual(OpticalDrag.position(initial:1,delta:-100,step:60,count:2),0)
        XCTAssertEqual(OpticalDrag.position(initial:1,delta:100,step:60,count:2),1)
    }
}
