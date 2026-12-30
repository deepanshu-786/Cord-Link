import XCTest
import Foundation
@testable import CordLink

private final class ObservedProgress:@unchecked Sendable {
    private let lock=NSLock()
    private var first:Double?
    func observe(_ event:EngineEvent){
        guard let bytes=event.bytes,let total=event.total,bytes>0,bytes<total else{return}
        lock.withLock{if first==nil{first=ProcessInfo.processInfo.systemUptime}}
    }
    var timestamp:Double? {lock.withLock{first}}
}

final class LiveProgressTests:XCTestCase {
    // A real subprocess emits progress JSON in small chunks, well under 64 KiB.
    // Require a positive intermediate update before EOF, not merely eventual delivery.
    func testSlowADBDownloadReportsProgressBeforeExit() async throws {
        let here=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("CordLink-live-progress-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false)
        defer{try? FileManager.default.removeItem(at:temp)}
        let phone=temp.appendingPathComponent("phone")
        try FileManager.default.createDirectory(at:phone,withIntermediateDirectories:false)
        let size=3*1024*1024
        let data=Data(repeating:0xA6,count:size)
        try data.write(to:phone.appendingPathComponent("sample.bin"))
        setenv("CORD_FIXTURE_ROOT",phone.path,1)
        setenv("CORD_FIXTURE_CHUNKED_PULL","1",1)
        defer{unsetenv("CORD_FIXTURE_ROOT");unsetenv("CORD_FIXTURE_CHUNKED_PULL")}
        let observed=ObservedProgress()
        let runner=EngineRun(toolDirectory:here.appendingPathComponent("build"))
        let output=temp.appendingPathComponent("finished.bin")
        let result=try await runner.call(tool:"cord-engine",args:["adb-pull","fixtureUSB","/sdcard/sample.bin",output.path],adbPath:here.appendingPathComponent("tests/fake_adb.py").path){event in observed.observe(event)}
        let end=ProcessInfo.processInfo.systemUptime
        let first=try XCTUnwrap(observed.timestamp)
        XCTAssertGreaterThan(end-first,1.0,"Intermediate byte counts must arrive while the copy is still running")
        XCTAssertEqual(result.bytes,Int64(size))
        XCTAssertEqual(try Data(contentsOf:output),data)
    }
}
