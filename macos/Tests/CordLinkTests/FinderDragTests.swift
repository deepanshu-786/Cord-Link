import XCTest
import AppKit
import UniformTypeIdentifiers
@testable import CordLink

final class FinderDragTests:XCTestCase {
    @MainActor func testNativePromisesCopyMultipleFilesAndFolderAtRequestedDestination() async throws{
        let here=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fm=FileManager.default,temp=fm.temporaryDirectory.appendingPathComponent("CordLink-promises-"+UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:temp)}
        let phone=temp.appendingPathComponent("phone"),dest=temp.appendingPathComponent("FinderDestination"),left=temp.appendingPathComponent("UnrelatedLeftPane")
        for url in [phone,dest,left,phone.appendingPathComponent("folder"),phone.appendingPathComponent("folder/empty")]{try fm.createDirectory(at:url,withIntermediateDirectories:false)}
        let data=Data(repeating:0xBC,count:200_000),other=Data("two".utf8)
        try data.write(to:phone.appendingPathComponent("source.dat"))
        try other.write(to:phone.appendingPathComponent("folder/nested.txt"))
        setenv("CORD_FIXTURE_ROOT",phone.path,1);defer{unsetenv("CORD_FIXTURE_ROOT")}
        let model=TransferModel(toolDirectory:here.appendingPathComponent("build"),persistReceipts:false)
        model.adbPath=here.appendingPathComponent("tests/fake_adb.py").path
        model.device=Device(serial:"fixtureUSB",name:"Fixture",status:"device",transport:"ADB")
        model.localDirectory=left.path
        let file=Entry(name:"source.dat",path:"/sdcard/source.dat",directory:false,size:Int64(data.count))
        let folder=Entry(name:"folder",path:"/sdcard/folder",directory:true,size:0)
        model.remoteEntries=[file,folder]
        let first=try XCTUnwrap(model.nativeWriter(file,remote:true) as? NSFilePromiseProvider)
        let explicit=try XCTUnwrap(model.nativeWriter(file,remote:true,externalOnly:true) as? NSFilePromiseProvider)
        XCTAssertFalse(explicit is InternalRowPromise)
        XCTAssertTrue(first is InternalRowPromise)
        let second=try XCTUnwrap(model.nativeWriter(folder,remote:true) as? NSFilePromiseProvider)
        let pasteboard=NSPasteboard(name:NSPasteboard.Name("CordLink-test-"+UUID().uuidString))
        defer{pasteboard.releaseGlobally()}
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([first]))
        let advertised=Set(pasteboard.types?.map(\.rawValue) ?? [])
        let receiveTypes=Set(NSFilePromiseReceiver.readableDraggedTypes)
        print("Promise advertised types:",advertised.sorted(),"receiver supported:",receiveTypes.sorted())
        XCTAssertFalse(advertised.intersection(receiveTypes).isEmpty,"Finder must see a native promise type")
        let receivers=pasteboard.readObjects(forClasses:[NSFilePromiseReceiver.self],options:nil) ?? []
        print("Native receiver count:",receivers.count)
        XCTAssertEqual(receivers.count,1)
        let packet=try JSONDecoder().decode(PaneDrag.self,from:try XCTUnwrap(pasteboard.data(forType:NSPasteboard.PasteboardType(PaneDrag.type.identifier))))
        XCTAssertEqual(packet.paths,[file.path])
        pasteboard.clearContents();XCTAssertTrue(pasteboard.writeObjects([explicit]))
        XCTAssertEqual(pasteboard.readObjects(forClasses:[NSFilePromiseReceiver.self],options:nil)?.count,1)
        XCTAssertNil(pasteboard.data(forType:NSPasteboard.PasteboardType(PaneDrag.type.identifier)))

        XCTAssertTrue(try fm.contentsOfDirectory(atPath:dest.path).isEmpty)
        // Exercise the same delegate that Finder calls after a successful drop.
        let oneDone=expectation(description:"file promise"),twoDone=expectation(description:"folder promise")
        FinderPromiseDelegate.shared.filePromiseProvider(first,writePromiseTo:dest.appendingPathComponent("Finder-renamed.dat")){err in XCTAssertNil(err);oneDone.fulfill()}
        FinderPromiseDelegate.shared.filePromiseProvider(second,writePromiseTo:dest.appendingPathComponent("folder")){err in XCTAssertNil(err);twoDone.fulfill()}
        await fulfillment(of:[oneDone,twoDone],timeout:25)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent("Finder-renamed.dat")),data)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent("folder/nested.txt")),other)
        XCTAssertTrue(fm.fileExists(atPath:dest.appendingPathComponent("folder/empty").path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:left.path).isEmpty)
        XCTAssertEqual(model.jobs.filter{$0.status=="Complete"}.count,2)
        // Wait for the post-transfer list refresh before exercising collision.
        for _ in 0..<100 where model.working {try await Task.sleep(for:.milliseconds(50))}
        let collision=try XCTUnwrap(model.nativeWriter(file,remote:true) as? NSFilePromiseProvider)
        let rejected=expectation(description:"existing destination rejected")
        FinderPromiseDelegate.shared.filePromiseProvider(collision,writePromiseTo:dest.appendingPathComponent("Finder-renamed.dat")){err in XCTAssertNotNil(err);rejected.fulfill()}
        await fulfillment(of:[rejected],timeout:5)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent("Finder-renamed.dat")),data)
        XCTAssertEqual(try Data(contentsOf:phone.appendingPathComponent("source.dat")),data)
    }
    @MainActor func testLazyAndPreparedFinderCopies() async throws {
        let here=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fm=FileManager.default,temp=fm.temporaryDirectory.appendingPathComponent("CordLink-stage-fixture-"+UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:temp)}
        let phone=temp.appendingPathComponent("phone"),left=temp.appendingPathComponent("left")
        for url in [phone,left,phone.appendingPathComponent("folder"),phone.appendingPathComponent("folder/empty")]{try fm.createDirectory(at:url,withIntermediateDirectories:false)}
        let bytes=Data(repeating:0xDA,count:200_000),nested=Data("nested".utf8)
        try bytes.write(to:phone.appendingPathComponent("source.bin"))
        try nested.write(to:phone.appendingPathComponent("folder/nested.txt"))
        setenv("CORD_FIXTURE_ROOT",phone.path,1);defer{unsetenv("CORD_FIXTURE_ROOT")}
        let model=TransferModel(toolDirectory:here.appendingPathComponent("build"),persistReceipts:false)
        model.adbPath=here.appendingPathComponent("tests/fake_adb.py").path
        model.device=Device(serial:"fixtureUSB",name:"Fixture",status:"device",transport:"ADB")
        model.localDirectory=left.path
        let file=Entry(name:"source.bin",path:"/sdcard/source.bin",directory:false,size:Int64(bytes.count))
        let folder=Entry(name:"folder",path:"/sdcard/folder",directory:true,size:0)
        model.remoteEntries=[file,folder];model.remoteSelection=[file.id]
        defer {
            for job in model.jobs where job.stagedFinder {
                let dir=URL(fileURLWithPath:job.localDirectory)
                if dir.deletingLastPathComponent().standardizedFileURL==fm.temporaryDirectory.standardizedFileURL && dir.lastPathComponent.hasPrefix("CordLink-Finder-"){try? fm.removeItem(at:dir)}
            }
        }
        let provider=model.lazyFinderProvider()
        XCTAssertTrue(model.jobs.isEmpty,"Drag creation must not copy until requested")
        let done=expectation(description:"receiver requests local representation")
        _ = provider.loadFileRepresentation(forTypeIdentifier:UTType.data.identifier){url,error in
            XCTAssertNil(error)
            if let url {XCTAssertEqual(try? Data(contentsOf:url),bytes)} else {XCTFail("Receiver did not get a local file")}
            done.fulfill()
        }
        await fulfillment(of:[done],timeout:25)
        for _ in 0..<160 where model.working {try await Task.sleep(for:.milliseconds(50))}
        XCTAssertTrue(model.preparedFinderSelection)
        XCTAssertEqual(model.jobs.filter{$0.status=="Complete" && $0.stagedFinder}.count,1)
        let writer=try XCTUnwrap(model.nativeWriter(file,remote:true,externalOnly:true) as? NSPasteboardItem)
        let url=try XCTUnwrap(URL(string:try XCTUnwrap(writer.string(forType:.fileURL))))
        XCTAssertEqual(try Data(contentsOf:url),bytes)
        model.remoteSelection=[file.id,folder.id]
        model.prepareFinderSelection()
        for _ in 0..<400 where model.working {try await Task.sleep(for:.milliseconds(50))}
        XCTAssertTrue(model.preparedFinderSelection)
        XCTAssertEqual(model.jobs.filter{$0.status=="Complete" && $0.stagedFinder}.count,2)
        let folderWriter=try XCTUnwrap(model.nativeWriter(folder,remote:true,externalOnly:true) as? NSPasteboardItem)
        let folderURL=try XCTUnwrap(URL(string:try XCTUnwrap(folderWriter.string(forType:.fileURL))))
        XCTAssertEqual(try Data(contentsOf:folderURL.appendingPathComponent("nested.txt")),nested)
        XCTAssertTrue(fm.fileExists(atPath:folderURL.appendingPathComponent("empty").path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:left.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf:phone.appendingPathComponent("source.bin")),bytes)
    }
}
