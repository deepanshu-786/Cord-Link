import XCTest
@testable import CordLink
final class PowerToolsTests:XCTestCase {
    func testCollisionPolicies() {
        XCTAssertNil(SafeNames.destination("A.jpg",directory:false,existing:["a.JPG"],policy:.skip))
        XCTAssertEqual(SafeNames.destination("A.jpg",directory:false,existing:["a.JPG","A (2).jpg"],policy:.keepBoth),"A (3).jpg")
        XCTAssertEqual(SafeNames.destination("photos.2026",directory:true,existing:["photos.2026"],policy:.keepBoth),"photos.2026 (2)")
        XCTAssertEqual(SafeNames.destination("notes.txt",directory:false,existing:[],policy:.skip),"notes.txt")
    }
    func testFolderCompareAndETA() {
        let a=Entry(name:"A.txt",path:"/a",directory:false,size:20)
        let b=Entry(name:"a.TXT",path:"/sdcard/a",directory:false,size:25)
        let c=Entry(name:"C.txt",path:"/c",directory:false,size:7)
        let d=Entry(name:"D.txt",path:"/sdcard/d",directory:false,size:8)
        let result=FolderComparison(local:[a,c],remote:[b,d])
        XCTAssertEqual(result.localOnly,[c]);XCTAssertEqual(result.remoteOnly,[d])
        XCTAssertEqual(result.sameName,1);XCTAssertEqual(result.differentMetadata,1)
        XCTAssertNotNil(etaLabel(total:100,completed:20,rate:10))
        XCTAssertNil(etaLabel(total:100,completed:20,rate:0))
    }
}
extension PowerToolsTests {
    func testDeepSearchFiltersNestedAndHidden() async throws {
        let tree:[String:[Entry]]=[
            "/root":[Entry(name:"trip",path:"/root/trip",directory:true,size:0),Entry(name:".secret",path:"/root/.secret",directory:true,size:0)],
            "/root/trip":[Entry(name:"photo.JPG",path:"/root/trip/photo.JPG",directory:false,size:20),Entry(name:"movie.mp4",path:"/root/trip/movie.mp4",directory:false,size:33)],
            "/root/.secret":[Entry(name:"private.jpg",path:"/root/.secret/private.jpg",directory:false,size:100)]
        ]
        let result=try await DeepSearch.scan(root:"/root",displayRoot:"Root",query:"",kind:.images,hidden:false,run:EngineRun()){path in tree[path] ?? []}
        XCTAssertEqual(result.hits.map{$0.entry.name},["photo.JPG"])
        XCTAssertEqual(result.hits.first?.parent,"/root/trip");XCTAssertFalse(result.limited)
    }
}
