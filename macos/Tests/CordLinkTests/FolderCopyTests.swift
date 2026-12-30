import XCTest
import Foundation
import AppKit
@testable import CordLink

final class FolderCopyTests:XCTestCase {
    @MainActor func testFolderUploadDownloadAndNoOverwrite() async throws {
        let here=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fm=FileManager.default
        let temp=fm.temporaryDirectory.appendingPathComponent("CordLink-test-"+UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:temp) }
        let phone=temp.appendingPathComponent("phone")
        let source=temp.appendingPathComponent("source")
        let dest=temp.appendingPathComponent("dest")
        let folder=source.appendingPathComponent("trip photos")
        let nested=folder.appendingPathComponent("nested")
        for p in [phone,source,dest,folder,nested,nested.appendingPathComponent("empty")] {
            try fm.createDirectory(at:p,withIntermediateDirectories:false)
        }
        let one=Data(repeating:0xA7,count:524288)
        let two=Data(repeating:0x31,count:127)
        try one.write(to:folder.appendingPathComponent("a quote '.bin"))
        try two.write(to:nested.appendingPathComponent(".hidden"))
        setenv("CORD_FIXTURE_ROOT",phone.path,1)
        defer {unsetenv("CORD_FIXTURE_ROOT")}
        let device=Device(serial:"fixtureUSB",name:"Fixture",status:"device",transport:"ADB")
        let adb=here.appendingPathComponent("tests/fake_adb.py").path
        let tools=here.appendingPathComponent("build")
        let entry=try FolderCopier.localEntry(folder)
        let upload=TransferJob(entry:entry,upload:true,device:device,localDirectory:source.path,remoteDirectory:"/sdcard",total:0)
        var observed:[Int64]=[]
        let copier=FolderCopier(run:EngineRun(toolDirectory:tools),job:upload,adbPath:adb){bytes,_ in observed.append(bytes)}
        let up=try await copier.perform()
        XCTAssertEqual(up.bytes,Int64(one.count+two.count))
        XCTAssertEqual(observed.last,up.bytes)
        XCTAssertEqual(try Data(contentsOf:phone.appendingPathComponent("trip photos/a quote '.bin")),one)
        XCTAssertTrue(fm.fileExists(atPath:phone.appendingPathComponent("trip photos/nested/empty").path))
        do {
            _=try await FolderCopier(run:EngineRun(toolDirectory:tools),job:upload,adbPath:adb){_,_ in}.perform()
            XCTFail("Should not overwrite existing folder")
        } catch { XCTAssertTrue(error.localizedDescription.contains("exists")) }
        let remote=Entry(name:"trip photos",path:"/sdcard/trip photos",directory:true,size:0)
        let download=TransferJob(entry:remote,upload:false,device:device,localDirectory:dest.path,remoteDirectory:"/sdcard",total:0)
        let down=try await FolderCopier(run:EngineRun(toolDirectory:tools),job:download,adbPath:adb){_,_ in}.perform()
        XCTAssertEqual(down.bytes,up.bytes)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent("trip photos/a quote '.bin")),one)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent("trip photos/nested/.hidden")),two)
        XCTAssertTrue(fm.fileExists(atPath:dest.appendingPathComponent("trip photos/nested/empty").path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath:dest.path).contains(where:{$0.hasSuffix(".partial")}))
    }

    @MainActor func testDropProviderAndSpeedUnits() async throws {
        let packet=PaneDrag(nonce:UUID(),remote:true,folder:"/sdcard",paths:["/sdcard/folder"])
        let provider=packet.provider()
        let data=try await provider.cordData(PaneDrag.type.identifier)
        let decoded=try JSONDecoder().decode(PaneDrag.self,from:data)
        XCTAssertEqual(decoded.nonce,packet.nonce)
        XCTAssertEqual(decoded.paths,packet.paths)
        let url=URL(fileURLWithPath:"/tmp/example",isDirectory:true)
        let external=NSItemProvider(object:url as NSURL)
        let loaded=try await external.cordFileURL()
        XCTAssertEqual(loaded.path,url.path)
        XCTAssertEqual(speedLabel(35_000_000),"280.0 Mbps")
        XCTAssertEqual(speedLabel(250_000_000),"2.00 Gbps")
    }
}
