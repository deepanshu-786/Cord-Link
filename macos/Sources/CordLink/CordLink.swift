import SwiftUI
import Darwin
import AppKit
import UniformTypeIdentifiers

struct Entry: Codable, Identifiable, Hashable, Sendable {
    let name: String
    let path: String
    let directory: Bool
    let size: Int64
    var id: String { path }
}
struct Device: Codable, Identifiable, Hashable, Sendable {
    let serial: String
    let name: String
    let status: String
    let transport: String
    var id: String { "\(transport):\(serial)" }
    var ready: Bool { status == "device" }
}
struct EngineEvent: Codable, Sendable {
    let event: String
    var message: String?
    var devices: [Device]?
    var items: [Entry]?
    var bytes: Int64?
    var total: Int64?
    var seconds: Double?
    var bytesPerSecond: Double?
    var path: String?
    var capacity:Int64?
    var available:Int64?
}
struct CordError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}
/// The native engine is launched without a shell; file bytes never pass
/// through SwiftUI or JSON. Only metadata and throttled progress are decoded.
final class EngineRun: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelRequested = false
    private let toolDirectory: URL?
    private let verify:Bool
    init(toolDirectory: URL?=nil,verify:Bool=false){self.toolDirectory=toolDirectory;self.verify=verify}
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelRequested = true
        if let p = process, p.isRunning { p.terminate() }
    }
    func checkCancellation() throws { if lock.withLock({cancelRequested}) { throw CordError(message:"Cancelled") } }
    func call(tool: String, args: [String], adbPath: String?, onProgress: @escaping @Sendable (EngineEvent)->Void = { _ in }) async throws -> EngineEvent {
        try await Task.detached(priority: .userInitiated) {
            let p = Process(), out = Pipe()
            let bundled = Bundle.main.resourceURL?.appendingPathComponent(tool)
            guard let path = [self.toolDirectory?.appendingPathComponent(tool), bundled, URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/\(tool)")].compactMap({$0}).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
                throw CordError(message: "\(tool) is missing. Build/install the transport helper first.")
            }
            p.executableURL = path
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["CORD_LINK_VERIFY_SHA256"] = self.verify ? "1":"0"
            if let adbPath { env["CORD_LINK_ADB"] = adbPath }
            else if let bundledADB = Bundle.main.resourceURL?.appendingPathComponent("adb"), FileManager.default.isExecutableFile(atPath: bundledADB.path) { env["CORD_LINK_ADB"] = bundledADB.path }
            p.environment = env
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try self.lock.withLock {
                if self.cancelRequested { throw CordError(message: "Cancelled") }
                try p.run()
                self.process = p
            }
            defer { self.lock.withLock { self.process = nil } }
            // Foundation's read(upToCount:) can accumulate data until its requested
            // length or EOF on macOS pipes. Our small JSON progress records must be
            // delivered as soon as the engine flushes them, not at transfer completion.
            var pending = Data(), final: EngineEvent?, failure: String?
            var buffer = [UInt8](repeating:0,count:65536)
            let fd=out.fileHandleForReading.fileDescriptor
            while true {
                let count=buffer.withUnsafeMutableBytes { Darwin.read(fd,$0.baseAddress,$0.count) }
                if count == 0 {break}
                if count < 0 {
                    if errno == EINTR {continue}
                    let code=errno
                    if p.isRunning {p.terminate()}
                    p.waitUntilExit()
                    throw CordError(message:"Could not read transfer progress (OS error \(code)).")
                }
                pending.append(contentsOf:buffer.prefix(count))
                while let newline = pending.firstIndex(of: 10) {
                    let record = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    guard let e = try? JSONDecoder().decode(EngineEvent.self, from: record) else { continue }
                    if e.event == "progress" { onProgress(e) }
                    else if e.event == "error" { failure = e.message }
                    else if e.event == "result" { final = e }
                }
                if pending.count > 32 * 1024 * 1024 { p.terminate(); throw CordError(message: "Transport response exceeded safe limit") }
            }
            p.waitUntilExit()
            if p.terminationStatus != 0 || failure != nil {
                throw CordError(message: failure ?? (p.terminationStatus == 130 ? "Cancelled" : "Transport exited (\(p.terminationStatus))."))
            }
            guard let final else { throw CordError(message: "Transport returned no final result.") }
            return final
        }.value
    }
}

struct TransferJob: Identifiable, Sendable {
    let id = UUID()
    let entry: Entry
    let upload: Bool
    let device: Device
    let localDirectory: String
    let remoteDirectory: String
    var status = "Queued"
    var completed: Int64 = 0
    var total: Int64
    var bytesPerSecond: Double?
    var sampleTime: Double = 0
    var sampleBytes: Int64 = 0
    var conflict:ConflictPolicy = .stop
    var verify = false
    var destinationName:String? = nil
    var deviceSession:UUID? = nil
    var externalPromise=false
    var stagedFinder=false
    var mountedFinder=false
    var finalName:String {destinationName ?? entry.name}
}

@MainActor final class TransferModel: ObservableObject {
    private let toolDirectory:URL?
    private let persistReceipts:Bool
    init(toolDirectory:URL?=nil,persistReceipts:Bool=true){self.toolDirectory=toolDirectory;self.persistReceipts=persistReceipts;if !persistReceipts{receipts=[]}}

    @Published var transport = "ADB"
    @Published var devices: [Device] = []
    @Published var device: Device?
    @Published var localDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path
    @Published var remoteDirectory = "/sdcard"
    @Published var localEntries: [Entry] = []
    @Published private var localListedPath:String?
    @Published private var remoteListedPath:String?
    @Published private var remoteListedDevice:String?
    var canCompare:Bool {!working && device != nil && localListedPath==localDirectory && remoteListedPath==remoteDirectory && remoteListedDevice==device?.id && remoteDirectory != "/"}
    @Published var remoteEntries: [Entry] = []
    @Published var localSelection = Set<String>()
    @Published var remoteSelection = Set<String>()
    @Published var jobs: [TransferJob] = []
    @Published var status = "Connect your Android with a data cable."
    @Published var working = false
    @Published var showHidden = false
    @Published var search = ""
    @Published var adbPath: String? = nil
    @Published var localSpace:Int64?
    @Published var remoteSpace:Int64?
    @Published var previewURL:URL?
    @Published var deepResults:SearchResults?
    @Published var searchRunning=false
    private var searchRemote=false
    private var searchDeviceID:String?
    func startDeepSearch(remote:Bool,query:String,kind:FileKind){
        guard !working,!searchRunning,(!remote || device != nil),!query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || kind != .all else{return}
        let root=remote ? remoteDirectory:localDirectory,display=displayPath(remote),d=device,adb=adbPath,hidden=showHidden
        let r=EngineRun(toolDirectory:toolDirectory);operation=r;working=true;searchRunning=true;deepResults=nil
        searchRemote=remote;searchDeviceID=d?.id;status="Searching subfolders…"
        Task {
            defer{working=false;searchRunning=false;operation=nil}
            do {
                let result=try await DeepSearch.scan(root:root,displayRoot:display,query:query,kind:kind,hidden:hidden,run:r){path in
                    if remote,let d {
                        return (try await r.call(tool:d.transport=="ADB" ? "cord-engine":"cord-mtp",args:[d.transport=="ADB" ? "adb-list":"list",d.serial,path],adbPath:adb)).items ?? []
                    }
                    return (try await r.call(tool:"cord-engine",args:["volume-list",root,path],adbPath:nil)).items ?? []
                }
                deepResults=result
                status="Search complete: "+String(result.hits.count)+" matches."
            }catch{status=error.localizedDescription}
        }
    }
    func openSearchParent(_ hit:SearchHit) {
        guard !working,(!searchRemote || device?.id==searchDeviceID) else{return}
        if searchRemote && transport=="MTP" {remoteNames[hit.parent]=hit.displayParent}
        navigate(hit.parent,remote:searchRemote)
    }
    func copySearchResults(_ ids:Set<String>){
        guard !working,let d=device,d.ready,(!searchRemote || d.id==searchDeviceID),let result=deepResults,!( !searchRemote && transport=="MTP" && remoteDirectory=="/") else{return}
        let entries=result.hits.filter{ids.contains($0.id)}.map(\.entry)
        queue(entries,upload:!searchRemote,device:d,local:localDirectory,remote:remoteDirectory)
    }
    @Published var conflictPolicy:ConflictPolicy = ConflictPolicy(rawValue:UserDefaults.standard.string(forKey:"cordlink.conflicts") ?? "") ?? .stop {didSet{UserDefaults.standard.set(conflictPolicy.rawValue,forKey:"cordlink.conflicts")}}
    @Published var verifyCopies=UserDefaults.standard.bool(forKey:"cordlink.verifySHA256") {didSet{UserDefaults.standard.set(verifyCopies,forKey:"cordlink.verifySHA256")}}
    @Published var queuePaused=false
    @Published private(set) var receipts:[TransferReceipt] = (try? JSONDecoder().decode([TransferReceipt].self,from:UserDefaults.standard.data(forKey:"cordlink.receipts.v1") ?? Data())) ?? []
    @Published private(set) var favorites:[FavoriteFolder] = (try? JSONDecoder().decode([FavoriteFolder].self,from:UserDefaults.standard.data(forKey:"cordlink.favorites.v1") ?? Data())) ?? []
    var visibleFavorites:[FavoriteFolder] {favorites.filter{$0.deviceID==nil || (transport=="ADB" && $0.deviceID==device?.id)}}
    func favoriteCurrent(remote:Bool) {
        guard !remote || (device != nil && transport=="ADB") else{return}
        let f=FavoriteFolder(path:remote ? remoteDirectory:localDirectory,deviceID:remote ? device?.id:nil)
        if !favorites.contains(f){favorites.append(f);saveFavorites()}
    }
    func removeFavorite(_ favorite:FavoriteFolder){favorites.removeAll{$0==favorite};saveFavorites()}
    private func saveFavorites(){UserDefaults.standard.set(try? JSONEncoder().encode(favorites),forKey:"cordlink.favorites.v1")}
    func goToPath(_ raw:String,remote:Bool) {
        let path=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if remote {
            guard !working,transport=="ADB",device != nil,(path=="/sdcard" || path.hasPrefix("/sdcard/")),!path.split(separator:"/").contains(".."),!path.split(separator:"/").contains(".") else{status="Enter a shared-storage path beginning /sdcard.";return}
            navigate(path,remote:true)
        }else{
            let p=(path as NSString).expandingTildeInPath
            var dir:ObjCBool=false
            guard p.hasPrefix("/"),FileManager.default.fileExists(atPath:p,isDirectory:&dir),dir.boolValue else{status="Mac folder does not exist.";return}
            navigate(p,remote:false)
        }
    }
    var folderComparison:FolderComparison {
        FolderComparison(local:localEntries.filter{showHidden || !$0.name.hasPrefix(".")},remote:remoteEntries.filter{showHidden || !$0.name.hasPrefix(".")})
    }
    func copyMissing(upload:Bool) {
        guard canCompare,let d=device,d.ready else{return}
        let comparison=folderComparison
        queue(upload ? comparison.localOnly:comparison.remoteOnly,upload:upload,device:d,local:localDirectory,remote:remoteDirectory,policy:.skip)
    }
    private func record(_ job:TransferJob) {
        receipts.insert(TransferReceipt(date:Date(),name:job.finalName,upload:job.upload,device:job.device.name,status:job.status,bytes:job.completed,verified:job.verify && job.status=="Complete"),at:0)
        if receipts.count>500 {receipts=Array(receipts.prefix(500))}
        if persistReceipts{UserDefaults.standard.set(try? JSONEncoder().encode(receipts),forKey:"cordlink.receipts.v1")}
    }
    func clearHistory(){receipts=[];UserDefaults.standard.removeObject(forKey:"cordlink.receipts.v1")}
    func exportHistory(){
        let panel=NSSavePanel();panel.nameFieldStringValue="Cord Link transfers.csv";panel.allowedContentTypes=[.commaSeparatedText]
        guard panel.runModal() == .OK,let url=panel.url else{return}
        // Quote every field; prevent formula execution in spreadsheets.
        func csv(_ s:String)->String {
            let safe=s.first.map{"=+-@\t\r".contains($0)}==true ? "'"+s:s
            return "\""+safe.replacingOccurrences(of:"\"",with:"\"\"")+"\""
        }
        let rows=receipts.map{r in [ISO8601DateFormatter().string(from:r.date),r.name,r.upload ? "Mac to Android":"Android to Mac",r.device,r.status,String(r.bytes),r.verified ? "yes":"no"].map(csv).joined(separator:",")}
        do{try (["Date,Name,Direction,Device,Status,Bytes,SHA256 verified"]+rows).joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8);status="History exported."}catch{status=error.localizedDescription}
    }
    func pauseQueue(){if !hasPendingPromises{queuePaused=true}}
    func retryFailed(){
        guard !working,queueTask==nil,let d=device,d.transport=="ADB" else{status="Retry failed MTP transfers by selecting the files again after refresh.";return}
        for i in jobs.indices where jobs[i].status.hasPrefix("Failed:") && !jobs[i].externalPromise && jobs[i].device.id==d.id {
            jobs[i].status="Queued";jobs[i].completed=0;jobs[i].sampleTime=0;jobs[i].sampleBytes=0;jobs[i].bytesPerSecond=nil
            jobs[i].conflict=conflictPolicy;jobs[i].destinationName=nil
        }
        resume()
    }
    func clearInactive(){guard !working else{return};jobs.removeAll{$0.status=="Complete" || $0.status=="Skipped" || $0.status.hasPrefix("Failed:")}}
    func removeQueued(){guard !working else{return};jobs.removeAll{$0.status=="Queued"}}
    private var previewCache:URL?
    private var operation: EngineRun?
    @Published private var localHistory=FolderHistory()
    @Published private var remoteHistory=FolderHistory()
    private var remoteParents:[String:String]=[:]
    private var remoteNames:[String:String]=[:]
    private var queueTask: Task<Void, Never>?
    private var generation = 0
    private var deviceSession=UUID()
    private var probing=false
    private var localLoadToken=UUID()
    @Published private(set) var remoteLoading=false
    private var pendingRemoteOpen:(entry:Entry,parent:String,device:String)?
    private var lastStorageRead=Date.distantPast
    private var lastStorageDevice:String?
    private var promiseCompletions:[UUID:(Error?)->Void]=[:]
    private var externalDrain=false
    @Published private(set) var mountStatus="Enable direct drag"
    @Published private(set) var mounted=false
    private var nativeMount:CordMountController?
    var mountedSession:UUID{deviceSession}
    var mountOccupied:Bool{nativeMount != nil}
    var canEnqueueMountedFetch:Bool{(!working || (externalDrain && !queuePaused)) && !jobs.contains(where:{$0.status=="Queued" && !$0.externalPromise})}
    func mountedList(_ device:Device,_ path:String,session:UUID) async throws->EngineEvent{
        guard deviceSession==session,self.device?.id==device.id,!working else{throw CordError(message:"USB transport busy or disconnected")}
        // Serialize USB metadata calls against ordinary transfers (critical in MTP).
        working=true
        defer{working=false}
        return try await run(device.transport=="ADB" ? "cord-engine":"cord-mtp",[device.transport=="ADB" ? "adb-list":"list",device.serial,path])
    }
    func toggleFinderMount(){
        if let existing=nativeMount {
            guard !working else{return}
            Task{do{try await existing.stop();nativeMount=nil;mounted=false;mountStatus="Enable direct drag"}catch{status=error.localizedDescription}}
            return
        }
        guard !working,let d=device,d.ready else{return}
        let controller=CordMountController(model:self,device:d,session:deviceSession)
        nativeMount=controller;mountStatus="Enable in Finder…"
        Task {
            do{
                try await controller.start()
                guard nativeMount === controller else{return}
                mounted=true;mountStatus="Direct drag on · Disable";status="Direct drag enabled · Cord Link stays your file browser"
                await controller.resolve(remoteEntries,parent:remoteDirectory)
            }catch{
                status=error.localizedDescription
                try? await controller.stop()
                if nativeMount === controller{nativeMount=nil;mounted=false;mountStatus="Enable direct drag"}
            }
        }
    }
    func resolveSelectedMountURLs(){
        guard mounted,let nativeMount else{return}
        let entries=selectedAndroidEntries,parent=remoteDirectory
        Task{await nativeMount.resolve(entries,parent:parent)}
    }
    func freshMountedDestination(_ entry:Entry)throws->URL{try stageDestination(entry)}
    func enqueueMountedFetch(_ entry:Entry,sourceFolder:String,device d:Device,session:UUID,destination:URL,completion:@escaping(Error?)->Void){
        guard device?.id==d.id,deviceSession==session,(!working || (externalDrain && !queuePaused)),!jobs.contains(where:{$0.status=="Queued" && !$0.externalPromise}) else{
            completion(CordError(message:"Device changed or another transfer is active"));return
        }
        let parent=destination.deletingLastPathComponent().path
        let job=TransferJob(entry:entry,upload:false,device:d,localDirectory:parent,remoteDirectory:sourceFolder,total:entry.size,conflict:.stop,verify:verifyCopies && d.transport=="ADB",destinationName:destination.lastPathComponent,deviceSession:session,externalPromise:true,stagedFinder:true,mountedFinder:true)
        promiseCompletions[job.id]=completion;jobs.append(job);queuePaused=false
        if queueTask==nil{externalDrain=true;working=true;queueTask=Task{await drain()}}
    }
    @Published private var stagedDragCopies:[String:URL]=[:]
    private func stagedKey(_ entry:Entry)->String {deviceSession.uuidString+"|"+entry.path+"|"+String(entry.size)}
    private func stagedCopy(_ entry:Entry)->URL? {
        guard let url=stagedDragCopies[stagedKey(entry)],FileManager.default.fileExists(atPath:url.path) else{return nil}
        return url
    }
    var selectedAndroidEntries:[Entry]{remoteEntries.filter{remoteSelection.contains($0.id)}}
    var preparedFinderSelection:Bool {
        let entries=selectedAndroidEntries
        return !entries.isEmpty && entries.allSatisfy{stagedCopy($0) != nil}
    }
    private func stageDestination(_ entry:Entry)throws->URL {
        try FolderCopier.validName(entry.name)
        // Isolated ephemeral copy; never synthesize a URL for an incomplete file.
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("CordLink-Finder-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        return folder.appendingPathComponent(entry.name,isDirectory:entry.directory)
    }
    func prepareFinderSelection(){
        guard !working,let d=device,d.ready else{return}
        let selected=selectedAndroidEntries,session=deviceSession,source=remoteDirectory
        for entry in selected where stagedCopy(entry)==nil{
            do{
                let url=try stageDestination(entry),key=stagedKey(entry)
                enqueuePromise(entry,device:d,session:session,sourceFolder:source,destination:url,staged:true){[weak self] error in
                    if error==nil{self?.stagedDragCopies[key]=url}
                }
            }catch{status=error.localizedDescription;break}
        }
    }
    func lazyFinderProvider()->NSItemProvider {
        guard !working,queueTask==nil,let d=device,d.ready,selectedAndroidEntries.count==1,let entry=selectedAndroidEntries.first else{return NSItemProvider()}
        let session=deviceSession,source=remoteDirectory
        return LazyFinderExport(entry:entry){[weak self] completion in
            guard let self else{completion(.failure(CordError(message:"Cord Link closed")));return}
            do{
                let url=try self.stageDestination(entry),key=self.stagedKey(entry)
                self.enqueuePromise(entry,device:d,session:session,sourceFolder:source,destination:url,staged:true){error in
                    if let error{completion(.failure(error))}
                    else{self.stagedDragCopies[key]=url;completion(.success(url))}
                }
            }catch{completion(.failure(error))}
        }.itemProvider()
    }
    var hasPendingPromises:Bool {!promiseCompletions.isEmpty}
    private func completePromise(_ id:UUID,_ error:Error?) {promiseCompletions.removeValue(forKey:id)?(error)}
    private func failPendingPromises(_ error:Error) {
        for index in jobs.indices where jobs[index].status=="Queued" && jobs[index].externalPromise {
            jobs[index].status="Failed: "+error.localizedDescription
            record(jobs[index])
            completePromise(jobs[index].id,error)
        }
    }
    func nativeWriter(_ entry:Entry,remote:Bool,externalOnly:Bool=false)->NSPasteboardWriting? {
        guard !working,queueTask==nil,(remote ? remoteEntries:localEntries).contains(entry) else{return nil}
        let payload=PaneDrag(nonce:dragNonce,remote:remote,folder:remote ? remoteDirectory:localDirectory,paths:[entry.id])
        guard let data=try? JSONEncoder().encode(payload) else{return nil}
        if !remote {
            let item=NSPasteboardItem()
            item.setData(data,forType:NSPasteboard.PasteboardType(PaneDrag.type.identifier))
            item.setString(URL(fileURLWithPath:entry.path).absoluteString,forType:.fileURL)
            return item
        }
        guard let d=device,d.ready,!(d.transport=="MTP" && remoteDirectory=="/") else{return nil}
        // Prepared snapshots use an ordinary, existing file URL (the same
        // pasteboard representation Finder uses for a local file). This is
        // the compatibility path for systems that decline remote promises.
        if let prepared=nativeMount?.url(for:entry) ?? stagedCopy(entry) {
            let item=NSPasteboardItem()
            if !externalOnly{item.setData(data,forType:NSPasteboard.PasteboardType(PaneDrag.type.identifier))}
            item.setString(prepared.absoluteString,forType:.fileURL)
            return item
        }
        let session=deviceSession,folder=remoteDirectory
        return FinderPromiseDelegate.shared.makePromise(entry:entry,internalPacket:externalOnly ? nil:data){[weak self] url,completion in
            guard let self else{completion(CordError(message:"Cord Link closed before the drop completed."));return}
            self.enqueuePromise(entry,device:d,session:session,sourceFolder:folder,destination:url,completion:completion)
        }
    }
    func selectedFinderWriters()->[NSPasteboardWriting] {
        guard !working,queueTask==nil else{return []}
        return remoteEntries.filter{remoteSelection.contains($0.id)}.compactMap{nativeWriter($0,remote:true,externalOnly:true)}
    }
    func exportSelectedToFinder(desktop:Bool) {
        guard !working,let d=device,d.ready,!(d.transport=="MTP" && remoteDirectory=="/") else{return}
        let entries=remoteEntries.filter{remoteSelection.contains($0.id)}
        guard !entries.isEmpty else{return}
        let target:URL
        if desktop {target=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop",isDirectory:true)}
        else {
            let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.prompt="Copy here"
            guard panel.runModal() == .OK,let url=panel.url else{return};target=url
        }
        queue(entries,upload:false,device:d,local:target.path,remote:remoteDirectory)
    }
    private func enqueuePromise(_ entry:Entry,device d:Device,session:UUID,sourceFolder:String,destination:URL,staged:Bool=false,completion:@escaping (Error?)->Void){
        do {
            // Only Finder's accepted file promise supplies the destination. Never
            // replace an existing path, even if the user has chosen Keep Both.
            guard destination.isFileURL,destination.path.hasPrefix("/"),device?.id==d.id,deviceSession==session,
                  remoteDirectory==sourceFolder,remoteEntries.contains(entry),
                  (!working || (externalDrain && !queuePaused)),!jobs.contains(where:{$0.status=="Queued" && !$0.externalPromise}) else {
                throw CordError(message:"Device or folder changed, or another transfer is busy. Drag again.")
            }
            try FolderCopier.validName(destination.lastPathComponent)
            var dir:ObjCBool=false
            let parent=destination.deletingLastPathComponent().path
            guard FileManager.default.fileExists(atPath:parent,isDirectory:&dir),dir.boolValue,!FileManager.default.fileExists(atPath:destination.path) else{
                throw CordError(message:"Finder destination is unavailable or already exists.")
            }
            let job=TransferJob(entry:entry,upload:false,device:d,localDirectory:parent,remoteDirectory:sourceFolder,total:entry.size,conflict:.stop,verify:verifyCopies && d.transport=="ADB",destinationName:destination.lastPathComponent,deviceSession:session,externalPromise:true,stagedFinder:staged)
            promiseCompletions[job.id]=completion;jobs.append(job)
            queuePaused=false
            if queueTask==nil {externalDrain=true;working=true;queueTask=Task{await drain()}}
        }catch{status=error.localizedDescription;completion(error)}
    }
    private func finishRemoteLoad(){
        remoteLoading=false;working=false
        guard let request=pendingRemoteOpen else{return}
        pendingRemoteOpen=nil
        if remoteDirectory==request.parent,device?.id==request.device,remoteEntries.contains(request.entry){open(request.entry,remote:true)}
    }
    func detectWhenDisconnected() async {
        guard !probing,!working,device==nil else{return}
        probing=true
        defer{probing=false}
        let mode=transport,token=generation
        guard let result=try? await run(mode=="ADB" ? "cord-engine":"cord-mtp",["devices"]),token==generation,mode==transport,!working,device==nil else{return}
        devices=result.devices ?? []
        if let found=devices.first(where:{$0.ready}) {
            lastStorageRead=Date.distantPast;deviceSession=UUID();device=found;remoteDirectory=mode=="ADB" ? "/sdcard":"/"
            remoteHistory=FolderHistory();remoteParents.removeAll();remoteNames.removeAll()
            working=true;remoteLoading=true;await loadRemoteInternal();finishRemoteLoad()
        } else if devices.contains(where:{$0.status=="unauthorized"}) {
            status="Unlock your phone and allow USB debugging."
        }
    }
    func run(_ tool: String, _ arguments: [String]) async throws -> EngineEvent {
        let r = EngineRun(toolDirectory:toolDirectory)
        return try await r.call(tool: tool, args: arguments, adbPath: adbPath)
    }
    func loadLocal() {
        let folder = localDirectory
        let token=UUID();localLoadToken=token
        let previousSelection=localListedPath==folder ? localSelection:[]
        localListedPath=nil
        Task {
            do {
                let e = try await run("cord-engine", ["volume-list",folder,folder])
                guard folder == localDirectory,token==localLoadToken else { return }
                localEntries = ordered(e.items ?? []);localSelection=previousSelection.intersection(Set(localEntries.map(\.id)));localListedPath=folder
                let values=try? URL(fileURLWithPath:folder).resourceValues(forKeys:[.volumeAvailableCapacityKey])
                localSpace=values?.volumeAvailableCapacity.map(Int64.init)
            } catch { if token==localLoadToken,folder==localDirectory{localEntries=[];localSelection=[];localSpace=nil;status = error.localizedDescription} }
        }
    }
    private func ordered(_ items: [Entry]) -> [Entry] {
        items.sorted { a,b in
            if a.directory != b.directory { return a.directory && !b.directory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    func chooseTransport(_ name: String) {
        guard !working,!mountOccupied else { return }
        deviceSession=UUID();lastStorageRead=Date.distantPast;lastStorageDevice=nil;transport = name; devices = []; device = nil; remoteEntries = [];remoteSelection=[]; remoteSpace=nil; remoteHistory=FolderHistory();remoteParents.removeAll();remoteNames.removeAll()
        remoteDirectory = name == "ADB" ? "/sdcard" : "/"
        discover()
    }
    func discover() {
        guard !working,!mountOccupied else { return }
        generation += 1;lastStorageRead=Date.distantPast;deviceSession=UUID(); let token = generation
        working = true; status = "Looking for a USB device…"
        let r = EngineRun(toolDirectory:toolDirectory); operation = r
        Task {
            defer { if token == generation { operation=nil;finishRemoteLoad() } }
            do {
                let e = try await r.call(tool: transport == "ADB" ? "cord-engine":"cord-mtp", args:["devices"], adbPath:adbPath)
                guard token == generation else { return }
                devices = e.devices ?? []
                if let d = devices.first(where: { $0.ready }) {
                    device = d; status = "Connected to \(d.name).";remoteLoading=true; await loadRemoteInternal()
                } else {
                    device = nil; remoteEntries = [];remoteSelection=[];remoteSpace=nil
                    status = devices.contains(where: { $0.status == "unauthorized" }) ? "Unlock your phone and allow USB debugging." : "No ready USB device. Check cable and phone USB mode."
                }
            } catch { devices = []; device = nil; remoteEntries = [];remoteSelection=[];remoteSpace=nil; status = error.localizedDescription }
        }
    }
    func selectDevice(_ d: Device) {
        guard !working,!mountOccupied,d.ready else { return }
        lastStorageRead=Date.distantPast;deviceSession=UUID();device = d; remoteDirectory = transport == "ADB" ? "/sdcard":"/"; remoteHistory=FolderHistory();remoteParents.removeAll();remoteNames.removeAll(); reloadRemote()
    }
    private func loadRemoteInternal() async {
        guard let d = device else { return }
        let p = remoteDirectory
        remoteListedPath=nil;remoteListedDevice=nil
        do {
            let e = try await run(d.transport == "ADB" ? "cord-engine":"cord-mtp",[d.transport == "ADB" ? "adb-list":"list",d.serial,p])
            guard p == remoteDirectory, d.id == device?.id else { return }
            let nextEntries=ordered(e.items ?? [])
            // ADB shared storage capacity is identical throughout /sdcard.
            // Do not block each folder transition on another USB shell command.
            if d.transport=="MTP" || lastStorageDevice != d.id || Date().timeIntervalSince(lastStorageRead)>30 {
                let space=try? await run(d.transport=="ADB" ? "cord-engine":"cord-mtp",[d.transport=="ADB" ? "adb-storage":"storage",d.serial,p])
                guard p==remoteDirectory,d.id==device?.id else{return}
                remoteSpace=space?.available;lastStorageRead=Date();lastStorageDevice=d.id
            }
            remoteEntries=nextEntries;remoteSelection.removeAll();remoteListedPath=p;remoteListedDevice=d.id
            if let nativeMount{Task{await nativeMount.resolve(nextEntries,parent:p)}}
            status = "\(remoteEntries.count) items · \(d.transport) over USB"
        } catch {
            remoteEntries=[];remoteSelection=[];remoteSpace=nil;remoteListedPath=nil;remoteListedDevice=nil
            let failure=error.localizedDescription
            if let found=try? await run(d.transport=="ADB" ? "cord-engine":"cord-mtp",["devices"]),!(found.devices ?? []).contains(where:{$0.id==d.id && $0.ready}) {
                device=nil;devices=found.devices ?? [];remoteHistory=FolderHistory();remoteParents.removeAll();remoteNames.removeAll()
                remoteDirectory=transport=="ADB" ? "/sdcard":"/";lastStorageRead=Date.distantPast
            }
            status=failure
        }
    }
    func reloadRemote() {
        guard !working, device != nil else { return }; working=true;remoteLoading=true;status="Opening Android folder…"
        Task {await loadRemoteInternal();finishRemoteLoad()}
    }
    func canBack(_ remote:Bool)->Bool { remote ? !working && !remoteHistory.back.isEmpty:!localHistory.back.isEmpty }
    func canForward(_ remote:Bool)->Bool { remote ? !working && !remoteHistory.forward.isEmpty:!localHistory.forward.isEmpty }
    func parentPath(_ remote:Bool)->String? {
        if remote {
            guard !working,device != nil else {return nil}
            if transport=="ADB" {
                guard remoteDirectory != "/sdcard" else{return nil}
                return URL(fileURLWithPath:remoteDirectory).deletingLastPathComponent().path
            }
            return remoteParents[remoteDirectory]
        }
        let parent=URL(fileURLWithPath:localDirectory).deletingLastPathComponent().path
        return parent==localDirectory ? nil:parent
    }
    func displayPath(_ remote:Bool)->String {
        guard remote,transport=="MTP",remoteDirectory != "/" else{return remote ? remoteDirectory:localDirectory}
        var path=remoteDirectory,parts:[String]=[],visited=Set<String>()
        while path != "/",visited.insert(path).inserted {
            parts.append(remoteNames[path] ?? path)
            guard let parent=remoteParents[path] else{break}
            path=parent
        }
        return "/"+parts.reversed().joined(separator:"/")
    }
    func navigate(_ path:String,remote:Bool) {
        if remote {
            guard !working,device != nil,path != remoteDirectory else{return}
            remoteHistory.visit(from:remoteDirectory,to:path);remoteDirectory=path;remoteEntries=[];remoteSelection.removeAll();reloadRemote()
        } else {
            guard path != localDirectory else{return}
            localHistory.visit(from:localDirectory,to:path);localDirectory=path;localEntries=[];localSelection.removeAll();loadLocal()
        }
    }
    func open(_ entry:Entry,remote:Bool) {
        guard entry.directory else {return}
        if remote {
            if working {
                if remoteLoading,let id=device?.id,remoteEntries.contains(entry) {
                    pendingRemoteOpen=(entry,remoteDirectory,id)
                    status="Finishing folder listing; opening "+entry.name+" next."
                } else {status="Android navigation is paused during the current operation. Try again when it finishes."}
                return
            }
            guard remoteEntries.contains(entry) else{status="Folder list changed. Select the folder again.";return}
            remoteParents[entry.path]=remoteDirectory;remoteNames[entry.path]=entry.name
        }else if !localEntries.contains(entry){status="Folder list changed. Select the folder again.";return}
        navigate(entry.path,remote:remote)
    }
    func goBack(remote:Bool) {
        if remote {
            guard !working,let p=remoteHistory.goBack(from:remoteDirectory) else{return}
            remoteDirectory=p;remoteEntries=[];remoteSelection.removeAll();reloadRemote()
        } else if let p=localHistory.goBack(from:localDirectory){localDirectory=p;localEntries=[];localSelection.removeAll();loadLocal()}
    }
    func goForward(remote:Bool) {
        if remote {
            guard !working,let p=remoteHistory.goForward(from:remoteDirectory) else{return}
            remoteDirectory=p;remoteEntries=[];remoteSelection.removeAll();reloadRemote()
        } else if let p=localHistory.goForward(from:localDirectory){localDirectory=p;localEntries=[];localSelection.removeAll();loadLocal()}
    }
    func goUp(remote:Bool) {if let path=parentPath(remote){navigate(path,remote:remote)}}
    func chooseLocal() {
        let panel=NSOpenPanel(); panel.canChooseDirectories=true; panel.canChooseFiles=false; panel.allowsMultipleSelection=false
        if panel.runModal() == .OK, let url=panel.url {navigate(url.path,remote:false)}
    }
    func quickLocation(_ path:String,remote:Bool) {
        if remote && transport=="MTP" && path != "/" {return}
        navigate(path,remote:remote)
    }
    func chooseADB() {
        let panel=NSOpenPanel(); panel.canChooseFiles=true;panel.canChooseDirectories=false
        if panel.runModal() == .OK, let url=panel.url, FileManager.default.isExecutableFile(atPath:url.path) { adbPath=url.path; discover() }
    }
    func manageRemote(rename: Bool, name: String) {
        guard !working, let d = device, !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return }
        guard !(d.transport == "MTP" && remoteDirectory == "/") else { status="Choose a storage folder."; return }
        let selected = remoteEntries.first(where: { remoteSelection.contains($0.id) })
        if rename && selected == nil { return }
        working=true
        Task {
            defer {working=false}
            do {
                _ = try await run(d.transport == "ADB" ? "cord-engine":"cord-mtp", [
                    d.transport == "ADB" ? (rename ? "adb-rename":"adb-mkdir") : (rename ? "rename":"mkdir"),
                    d.serial, rename ? selected!.path : remoteDirectory, name
                ])
                await loadRemoteInternal()
            } catch {status=error.localizedDescription}
        }
    }
    private let dragNonce=UUID()
    @Published private var copiedEntries:[Entry]=[]
    @Published private var copiedRemote:Bool?=nil
    private var copiedDeviceID:String?
    func copySelection(_ ids:Set<String>,remote:Bool) {
        copiedEntries=(remote ? remoteEntries:localEntries).filter{ids.contains($0.id)}
        copiedRemote=remote;copiedDeviceID=remote ? device?.id:nil
        status="Copied \(copiedEntries.count) item(s). Paste in the other pane."
    }
    func canPaste(_ destinationRemote:Bool)->Bool {
        guard !working,!copiedEntries.isEmpty,let source=copiedRemote,source != destinationRemote,let d=device,d.ready else{return false}
        if destinationRemote {return !(d.transport=="MTP" && remoteDirectory=="/")}
        return copiedDeviceID==d.id
    }
    func pasteSelection(intoRemote:Bool) {
        guard canPaste(intoRemote),let d=device else{status="Copy files from the other pane first.";return}
        queue(copiedEntries,upload:intoRemote,device:d,local:localDirectory,remote:remoteDirectory)
    }
    func copyToOtherPane(_ ids:Set<String>,remote:Bool) {
        guard !working,let d=device,d.ready,!( !remote && d.transport=="MTP" && remoteDirectory=="/") else{status="Connect Android and choose a storage folder.";return}
        let items=(remote ? remoteEntries:localEntries).filter{ids.contains($0.id)}
        queue(items,upload:!remote,device:d,local:localDirectory,remote:remoteDirectory)
    }
    func clearFinished(){jobs.removeAll{$0.status=="Complete"}}
    func preview(_ e:Entry,remote:Bool) {
        guard !e.directory else{return}
        if !remote {previewURL=URL(fileURLWithPath:e.path);return}
        guard !working,let d=device,d.ready else{return}
        guard e.size<=200*1024*1024 else{status="Preview is limited to 200 MB. Copy larger files to Mac first.";return}
        working=true;status="Preparing Quick Look preview…"
        let r=EngineRun(toolDirectory:toolDirectory);operation=r
        Task {
            defer {working=false;operation=nil}
            do {
                try FolderCopier.validName(e.name)
                let dir=FileManager.default.temporaryDirectory.appendingPathComponent("CordLink-preview-"+UUID().uuidString,isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
                let dest=dir.appendingPathComponent(e.name)
                do {
                    _=try await r.call(tool:d.transport=="ADB" ? "cord-engine":"cord-mtp",args:[d.transport=="ADB" ? "adb-pull":"pull",d.serial,e.path,dest.path],adbPath:adbPath)
                    previewCache=dir;previewURL=dest;status="Previewing a temporary copy; the phone file is unchanged."
                } catch {try? FileManager.default.removeItem(at:dir);throw error}
            }catch{status=error.localizedDescription}
        }
    }
    func closePreview(){
        if let cache=previewCache {try? FileManager.default.removeItem(at:cache);previewCache=nil}
    }
    func removeItems(_ ids:Set<String>,remote:Bool) {
        guard !working else{return}
        let entries=(remote ? remoteEntries:localEntries).filter{ids.contains($0.id)}
        guard !entries.isEmpty else{return}
        let d=device
        if remote && (d==nil || remoteDirectory=="/"){status="Choose a storage folder first.";return}
        working=true
        Task {
            defer {working=false}
            var removed=0
            do {
                for e in entries {
                    if remote,let d {
                        _=try await run(d.transport=="ADB" ? "cord-engine":"cord-mtp",[d.transport=="ADB" ? "adb-remove":"remove",d.serial,e.path,e.directory ? "folder":"file"])
                    } else {
                        let url=URL(fileURLWithPath:e.path)
                        try await Task.detached{try FileManager.default.trashItem(at:url,resultingItemURL:nil)}.value
                    }
                    removed+=1
                }
                status="Removed \(removed) item(s)."
            } catch {status="Removed \(removed) item(s). \(error.localizedDescription)"}
            if remote {await loadRemoteInternal()} else {loadLocal()}
        }
    }
    func reveal(_ e:Entry){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:e.path)])}
    func localNewFolder(_ name:String) {
        guard !name.isEmpty,name != ".",name != "..",!name.contains("/") else{return}
        let url=URL(fileURLWithPath:localDirectory).appendingPathComponent(name,isDirectory:true)
        Task{
            do {try await Task.detached {try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)}.value;loadLocal()}
            catch{status=error.localizedDescription}
        }
    }
    func localRename(_ entry:Entry,_ name:String) {
        guard !name.isEmpty,name != ".",name != "..",!name.contains("/") else{return}
        let source=URL(fileURLWithPath:entry.path),dest=source.deletingLastPathComponent().appendingPathComponent(name)
        Task{
            do {try await Task.detached {try FileManager.default.moveItem(at:source,to:dest)}.value;loadLocal()}
            catch{status=error.localizedDescription}
        }
    }
    func dragProvider(_ entry:Entry,remote:Bool)->NSItemProvider {
        let selection=remote ? remoteSelection:localSelection
        let paths=selection.contains(entry.id) ? Array(selection):[entry.id]
        return PaneDrag(nonce:dragNonce,remote:remote,folder:remote ? remoteDirectory:localDirectory,paths:paths).provider()
    }
    func acceptDrop(_ providers:[NSItemProvider],intoRemote:Bool)->Bool {
        guard !working,let d=device,d.ready,!(intoRemote && d.transport=="MTP" && remoteDirectory=="/") else {
            status="Connect Android and choose a storage folder first.";return false
        }
        let local=localDirectory,remote=remoteDirectory
        let localSnapshot=localEntries,remoteSnapshot=remoteEntries
        guard providers.contains(where:{$0.hasItemConformingToTypeIdentifier(PaneDrag.type.identifier) || (intoRemote && $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))}) else{return false}
        working=true
        Task {
            defer {if queueTask==nil{working=false}}
            do {
                var entries:[Entry]=[]
                for provider in providers {
                    if provider.hasItemConformingToTypeIdentifier(PaneDrag.type.identifier) {
                        let packet=try JSONDecoder().decode(PaneDrag.self,from:await provider.cordData(PaneDrag.type.identifier))
                        guard packet.nonce==dragNonce,packet.remote != intoRemote,
                              packet.folder==(packet.remote ? remote:local) else {throw CordError(message:"Drag to the opposite file pane")}
                        let source=packet.remote ? remoteSnapshot:localSnapshot
                        let found=source.filter{packet.paths.contains($0.id)}
                        guard !found.isEmpty else {throw CordError(message:"Dragged files are no longer available")}
                        entries.append(contentsOf:found)
                    } else if intoRemote && provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        let url=try await provider.cordFileURL()
                        entries.append(try await Task.detached(priority:.utility){try FolderCopier.localEntry(url)}.value)
                    }
                }
                guard device?.id==d.id,localDirectory==local,remoteDirectory==remote else {throw CordError(message:"Destination changed. Drop again.")}
                var seen=Set<String>()
                entries=entries.filter{seen.insert($0.path).inserted}
                working=false
                queue(entries,upload:intoRemote,device:d,local:local,remote:remote)
            } catch {status=error.localizedDescription}
        }
        return true
    }
    private func queue(_ entries:[Entry],upload:Bool,device:Device,local:String,remote:String,policy:ConflictPolicy?=nil) {
        guard !entries.isEmpty else {status="No valid files or folders selected.";return}
        for e in entries {
            jobs.append(TransferJob(entry:e,upload:upload,device:device,localDirectory:local,remoteDirectory:remote,total:e.size,conflict:policy ?? conflictPolicy,verify:verifyCopies && device.transport=="ADB",deviceSession:deviceSession))
        }
        if queueTask==nil && !working && !queuePaused {working=true;queueTask=Task {await drain()}}
    }
    func enqueue(upload:Bool) {
        guard !working,let d=device,d.ready,!(upload && d.transport=="MTP" && remoteDirectory=="/") else {status="Select an Android storage folder first.";return}
        let selected=(upload ? localEntries:remoteEntries).filter{(upload ? localSelection:remoteSelection).contains($0.id)}
        queue(selected,upload:upload,device:d,local:localDirectory,remote:remoteDirectory)
    }
    private func updateProgress(_ id:UUID,bytes:Int64,total:Int64?) {
        guard let i=jobs.firstIndex(where:{$0.id==id}),jobs[i].status=="Transferring" else{return}
        if let total,total>=0 {jobs[i].total=total}
        let b=max(jobs[i].completed,bytes),now=ProcessInfo.processInfo.systemUptime
        if jobs[i].sampleTime==0 {jobs[i].sampleTime=now;jobs[i].sampleBytes=b}
        else if now-jobs[i].sampleTime>=0.15 {
            let speed=Double(max(0,b-jobs[i].sampleBytes))/(now-jobs[i].sampleTime)
            jobs[i].bytesPerSecond=speed
            jobs[i].sampleTime=now;jobs[i].sampleBytes=b
        }
        jobs[i].completed=b
    }
    func cancel() { operation?.cancel() }
    private func drain() async {
        working=true
        defer {
            working=false;queueTask=nil;operation=nil;loadLocal()
            if !queuePaused && jobs.contains(where:{$0.status=="Queued"}) {working=true;queueTask=Task{await drain()}}else{externalDrain=false}
        }
        while !queuePaused, let pending=jobs.first(where: {$0.status=="Queued"}) {
            guard let index=jobs.firstIndex(where:{$0.id==pending.id}) else { break }
            guard device?.id==pending.device.id else {status="Reconnect and select the original device to resume.";queuePaused=true;failPendingPromises(CordError(message:status));break}
            if pending.device.transport=="MTP" && pending.deviceSession != deviceSession {
                status="MTP session changed. Remove queued items and select them again after refreshing."
                queuePaused=true;failPendingPromises(CordError(message:status));break
            }
            var next=pending
            let d=next.device,e=next.entry
            let r=EngineRun(toolDirectory:toolDirectory,verify:next.verify);operation=r
            jobs[index].status="Transferring"
            jobs[index].sampleTime=ProcessInfo.processInfo.systemUptime
            do {
                if next.conflict != .stop {
                    let names:[String]
                    if next.upload {
                        names=(try await r.call(tool:d.transport=="ADB" ? "cord-engine":"cord-mtp",args:[d.transport=="ADB" ? "adb-list":"list",d.serial,next.remoteDirectory],adbPath:adbPath)).items?.map(\.name) ?? []
                    } else {
                        let folder=next.localDirectory
                        names=try await Task.detached{try FileManager.default.contentsOfDirectory(atPath:folder)}.value
                    }
                    guard let name=SafeNames.destination(e.name,directory:e.directory,existing:names,policy:next.conflict) else {
                        if next.conflict == .skip {
                            jobs[index].status="Skipped";record(jobs[index]);operation=nil;continue
                        }
                        throw CordError(message:"Cannot choose a unique destination name")
                    }
                    next.destinationName=name;jobs[index].destinationName=name
                }
                let localTarget=URL(fileURLWithPath:next.localDirectory).appendingPathComponent(next.finalName).path
                let remoteTarget=next.remoteDirectory+"/"+next.finalName
                let command:[String]
                if d.transport=="ADB" {
                    command=next.upload ? ["adb-push",d.serial,e.path,remoteTarget]:["adb-pull",d.serial,e.path,localTarget]
                }else{command=next.upload ? ["push",d.serial,e.path,next.remoteDirectory,next.finalName]:["pull",d.serial,e.path,localTarget]}
                if e.directory {
                    let copier=FolderCopier(run:r,job:next,adbPath:adbPath){[weak self] bytes,total in self?.updateProgress(pending.id,bytes:bytes,total:total)}
                    let result=try await copier.perform()
                    jobs[index].completed=result.bytes;jobs[index].total=result.bytes
                    jobs[index].bytesPerSecond=Double(result.bytes)/result.seconds
                }else {
                    let result=try await r.call(tool:d.transport=="ADB" ? "cord-engine":"cord-mtp",args:command,adbPath:adbPath){[weak self] ev in
                        Task{@MainActor in self?.updateProgress(pending.id,bytes:ev.bytes ?? 0,total:ev.total)}
                    }
                    jobs[index].completed=result.bytes ?? e.size;jobs[index].bytesPerSecond=result.bytesPerSecond
                }
                jobs[index].status="Complete";status="Transferred "+next.finalName
                record(jobs[index]);completePromise(pending.id,nil)
            } catch {
                jobs[index].status="Failed: "+error.localizedDescription;status=error.localizedDescription
                record(jobs[index]);completePromise(pending.id,error);failPendingPromises(error);queuePaused=true;break
            }
            operation=nil
        }
        // Keep the selection of prepared exports visible after a read-only
        // transfer refresh, but never reselect paths in a different session.
        let selectionBeforeRefresh=remoteSelection
        let folderBeforeRefresh=remoteDirectory,sessionBeforeRefresh=deviceSession
        let keepPreparedSelection=selectedAndroidEntries.contains{stagedCopy($0) != nil}
        lastStorageRead=Date.distantPast
        await loadRemoteInternal()
        if keepPreparedSelection && device != nil && remoteDirectory==folderBeforeRefresh && deviceSession==sessionBeforeRefresh {
            remoteSelection=selectionBeforeRefresh.intersection(Set(remoteEntries.map(\.id)))
        }
    }
    func resume() { guard !working,queueTask==nil else {return};queuePaused=false;working=true;queueTask=Task { await drain() } }
}

extension View { func cordGlass(radius:CGFloat=19)->some View { opticalGlass(radius:radius) } }
private let byteFormat=ByteCountFormatter()
func pretty(_ n:Int64)->String { n<0 ? "—" : byteFormat.string(fromByteCount:n) }

struct FilePane: View {
    let title:String
    let path:String
    let entries:[Entry]
    @Binding var selection:Set<String>
    let back:()->Void
    let forward:()->Void
    let up:()->Void
    let canBack:Bool
    let canForward:Bool
    let canUp:Bool
    let locations:[(String,String)]
    let selectLocation:(String)->Void
    let open:(Entry)->Void
    let copy:(Set<String>)->Void
    let copyAcross:(Set<String>)->Void
    let paste:()->Void
    let canPaste:Bool
    let createFolder:()->Void
    let rename:(Entry)->Void
    let inspect:(Entry)->Void
    let reveal:((Entry)->Void)?
    let preview:(Entry)->Void
    let remove:(Set<String>)->Void
    let freeSpace:Int64?
    let remote:Bool
    let allowDrag:Bool
    let allowDrop:Bool
    let writer:(Entry)->NSPasteboardWriting?
    let internalDrag:(Entry)->NSItemProvider
    let drop:([NSItemProvider])->Bool
    @State private var dropTargeted=false
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Image(systemName:title=="Mac" ? "laptopcomputer" : "externaldrive.connected.to.line.below").font(.system(size:18,weight:.medium))
                Text(title).font(.system(size:17,weight:.semibold))
                Spacer()
                Menu {
                    ForEach(locations,id:\.1){location in Button(location.0){selectLocation(location.1)}}
                } label:{Image(systemName:"folder.badge.gearshape")}.menuStyle(.borderlessButton).help("Quick locations")
                HStack(spacing:5) {
                    if selection.count==1,let selected=entries.first(where:{selection.contains($0.id) && $0.directory}) {
                        Button{open(selected)}label:{Image(systemName:"arrow.turn.down.right").frame(width:22,height:22)}.buttonStyle(.borderless).help("Open selected folder").accessibilityLabel("Open selected folder")
                    }
                    Button(action:back){Image(systemName:"chevron.left").frame(width:22,height:22)}.buttonStyle(.borderless).disabled(!canBack).help("Back")
                    Button(action:forward){Image(systemName:"chevron.right").frame(width:22,height:22)}.buttonStyle(.borderless).disabled(!canForward).help("Forward")
                    Button(action:up){Image(systemName:"arrow.up").frame(width:22,height:22)}.buttonStyle(.borderless).disabled(!canUp).help("Parent folder")
                }
            }.padding(.horizontal,17).padding(.vertical,13)
            Text(path).font(.system(size:10,design:.monospaced)).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal,17).padding(.bottom,10)
            Divider()
            NativeFileTable(entries:entries,selection:$selection,remote:remote,open:open,preview:preview,copy:copy,copyAcross:copyAcross,paste:paste,canPaste:canPaste,createFolder:createFolder,rename:rename,inspect:inspect,reveal:reveal,remove:remove,writer:writer,internalDrag:internalDrag,drop:drop,allowDrag:allowDrag,allowDrop:allowDrop)
                .overlay(alignment:.center){
                    if entries.isEmpty {
                        VStack(spacing:8){Image(systemName:"folder").font(.system(size:30,weight:.ultraLight));Text("No files to display").font(.callout)}
                            .foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                }
            Divider()
            HStack{Text("\(entries.count) items").foregroundStyle(.secondary);if let space=freeSpace {Text("· "+pretty(space)+" free").foregroundStyle(.secondary)};Spacer();Text(dropTargeted ? "Drop to copy" : "\(selection.count) selected").foregroundStyle(.secondary)}.font(.caption).padding(12)
        }.frame(minWidth:300,minHeight:360).cordGlass()
        .overlay {RoundedRectangle(cornerRadius:19).strokeBorder(dropTargeted ? Color.primary.opacity(0.72):Color.clear,lineWidth:2).allowsHitTesting(false)}
    }
}
struct TransferRow: View {
    let job:TransferJob
    private var fraction:Double {job.total>0 ? min(1.0,Double(job.completed)/Double(job.total)):0}
    private var progressText:String {
        let percent=Int(fraction*100)
        return "\(percent)% · \(pretty(job.completed)) / \(pretty(job.total))"
    }
    var body:some View {
        HStack{
            Image(systemName:job.upload ? "arrow.up.right":"arrow.down.left").foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:3){
                Text(job.finalName).lineLimit(1).font(.callout)
                Text(job.status).font(.caption).foregroundStyle(.secondary)
                if !job.upload {
                    Text(job.mountedFinder ? (job.status=="Complete" ? "Downloaded for Finder":"Finder requested download") : job.stagedFinder ? (job.status=="Complete" ? "Finder copy ready to drag":"Preparing Finder copy") : ((job.externalPromise ? "Finder → ":"Mac → ")+job.localDirectory)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if job.status=="Transferring"{
                    if job.total>0{
                        ProgressView(value:fraction).tint(.gray)
                        Text(progressText).font(.caption.monospacedDigit())
                        if let eta=etaLabel(total:job.total,completed:job.completed,rate:job.bytesPerSecond){Text(eta).font(.caption).foregroundStyle(.secondary)}
                    }else{
                        ProgressView()
                        Text(job.entry.directory ? "Scanning folder…":"Preparing…").font(.caption)
                    }
                }
            }
            Spacer()
            VStack(alignment:.trailing){
                Text(job.status=="Complete" ? "100% · "+pretty(job.total):pretty(job.total)).font(.caption).monospacedDigit()
                if job.status=="Transferring" || job.bytesPerSecond != nil {Text(speedLabel(job.bytesPerSecond)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)}
            }
        }
    }
}
struct TransferPanel:View {
    @ObservedObject var model:TransferModel
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("Transfers",systemImage:"arrow.left.arrow.right").font(.headline)
                Spacer()
                if model.working {
                    if model.jobs.contains(where:{$0.status=="Transferring"}){Button(model.queuePaused ? "Pausing…" : "Pause after item",action:model.pauseQueue).disabled(model.queuePaused || model.hasPendingPromises).cordGlassButton()}
                    Button("Cancel",action:model.cancel).cordGlassButton()
                }
                else if model.jobs.contains(where:{$0.status=="Queued"}){Button("Resume queue",action:model.resume).cordGlassButton()}
                Text("\(model.jobs.filter{$0.status=="Complete"}.count) complete").foregroundStyle(.secondary).font(.caption)
                if !model.working {
                    Menu("Queue") {
                        Button("Retry failed ADB transfers",action:model.retryFailed).disabled(model.device?.transport != "ADB" || !model.jobs.contains{$0.status.hasPrefix("Failed:")})
                        Button("Remove queued items",action:model.removeQueued).disabled(!model.jobs.contains{$0.status=="Queued"})
                        Button("Clear finished & failed",action:model.clearInactive)
                    }.menuStyle(.borderlessButton)
                }
            }
            if model.jobs.isEmpty{
                Text("Drag files or folders between panes, from Finder to Android, or from Android onto your desktop or a Finder folder. Existing files are never silently replaced.")
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical,7)
            }else{
                ScrollView{VStack(spacing:8){ForEach(model.jobs){job in TransferRow(job:job)}}}.frame(maxHeight:124)
            }
        }.padding(15).cordGlass(radius:16)
    }
}
struct ContentView: View {
    @StateObject private var model=TransferModel()
    @ObservedObject var appearance: AppearanceModel
    @State private var showAppearance=false
    @State private var showPowerTools=false
    @State private var showDeepSearch=false
    @State private var kindFilter=FileKind.all
    @State private var manage: String? = nil
    @State private var enteredName = ""
    @State private var showManager = false
    @State private var manageRemoteSide=true
    @State private var manageEntry:Entry?
    @State private var infoEntry:Entry?
    @State private var showInfo=false
    @State private var removalIDs=Set<String>()
    @State private var removalRemote=false
    @State private var showRemove=false
    private func promptRemove(_ ids:Set<String>,remote:Bool){
        removalIDs=ids;removalRemote=remote;showRemove=true
    }
    private func prompt(_ remote:Bool,entry:Entry?=nil) {
        manageRemoteSide=remote;manageEntry=entry
        manage=entry==nil ? "New folder":"Rename"
        enteredName=entry?.name ?? "";showManager=true
    }
    private var home:String{FileManager.default.homeDirectoryForCurrentUser.path}
    private var localPlaces:[(String,String)]{[("Home",home),("Desktop",home+"/Desktop"),("Documents",home+"/Documents"),("Downloads",home+"/Downloads"),("Pictures",home+"/Pictures")]}
    private var remotePlaces:[(String,String)]{ model.transport=="ADB" ? [("Internal storage","/sdcard"),("Download","/sdcard/Download"),("Camera","/sdcard/DCIM"),("Pictures","/sdcard/Pictures"),("Music","/sdcard/Music"),("Movies","/sdcard/Movies")] : [("Storage devices","/")] }
    private func filtered(_ entries:[Entry])->[Entry] {
        entries.filter { kindFilter.matches($0) && (model.showHidden || !$0.name.hasPrefix(".")) && (model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search)) }
    }
    var body:some View {
        VStack(spacing:16) {
            HStack(spacing:14) {
                Image(systemName:"cable.connector").font(.system(size:27,weight:.medium)).frame(width:52,height:52).cordGlass(radius:15)
                VStack(alignment:.leading,spacing:3) {
                    Text("Cord Link").font(.system(size:25,weight:.semibold,design:.default))
                    Text("Your files. Directly.").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                OpticalSegments(options:[("ADB","ADB"),("MTP","MTP")],label:"USB transfer mode",selection:Binding(get:{model.transport},set:{model.chooseTransport($0)}),choose:{model.chooseTransport($0)},locked:model.working || model.mountOccupied)
                    .frame(width:132)
                Button{ model.discover() } label:{ Label("Refresh",systemImage:"arrow.clockwise") }.cordGlassButton().disabled(model.working || model.mountOccupied)
                Button{ showAppearance=true } label:{ Label("Appearance",systemImage:"circle.lefthalf.filled") }
                    .cordGlassButton().help("Light, Dark and Custom themes")
                Button{showPowerTools=true} label:{Label("Tools",systemImage:"bolt.circle")}.cordGlassButton()
                Button{model.chooseADB()} label:{Image(systemName:"gearshape")}.cordGlassButton().help("Locate adb executable").disabled(model.working)
            }
            HStack{
                Label(model.status,systemImage:model.device != nil ? "checkmark.circle":"cable.connector.slash").lineLimit(2).font(.callout)
                Spacer()
                if !model.devices.isEmpty {
                    Menu(model.device?.name ?? "Select device"){
                        ForEach(model.devices){d in Button("\(d.name) · \(d.status)"){model.selectDevice(d)}.disabled(!d.ready || model.working || model.mountOccupied)}
                    }.menuStyle(.borderlessButton)
                }
                if model.working{ProgressView().controlSize(.small)}
            }.padding(12).cordGlass(radius:13)
            HStack(spacing:12) {
                FilePane(title:"Mac",path:model.displayPath(false),entries:filtered(model.localEntries),selection:$model.localSelection,
                    back:{model.goBack(remote:false)},forward:{model.goForward(remote:false)},up:{model.goUp(remote:false)},canBack:model.canBack(false),canForward:model.canForward(false),canUp:model.parentPath(false) != nil,locations:localPlaces+model.visibleFavorites.filter{$0.deviceID==nil && !localPlaces.map(\.1).contains($0.path)}.map{("★ "+$0.title,$0.path)},selectLocation:{model.quickLocation($0,remote:false)},
                    open:{model.open($0,remote:false)},copy:{model.copySelection($0,remote:false)},copyAcross:{model.copyToOtherPane($0,remote:false)},paste:{model.pasteSelection(intoRemote:false)},canPaste:model.canPaste(false),createFolder:{prompt(false)},rename:{prompt(false,entry:$0)},inspect:{infoEntry=$0;showInfo=true},reveal:{model.reveal($0)},preview:{model.preview($0,remote:false)},remove:{promptRemove($0,remote:false)},freeSpace:model.localSpace,remote:false,allowDrag:!model.working,allowDrop:!model.working && model.device != nil,writer:{model.nativeWriter($0,remote:false)},internalDrag:{model.dragProvider($0,remote:false)},drop:{model.acceptDrop($0,intoRemote:false)})
                VStack(spacing:13) {
                    Button{model.enqueue(upload:true)} label:{Image(systemName:"arrow.right").font(.system(size:18,weight:.medium)).frame(width:42,height:42)}.cordGlassButton().help("Copy selected Mac files to Android").disabled(model.device==nil || model.localSelection.isEmpty || model.working)
                    Button{model.enqueue(upload:false)} label:{Image(systemName:"arrow.left").font(.system(size:18,weight:.medium)).frame(width:42,height:42)}.cordGlassButton().help("Copy selected Android files to Mac").disabled(model.device==nil || model.remoteSelection.isEmpty || model.working)
                }
                FilePane(title:model.device?.name ?? "Android",path:model.displayPath(true),entries:filtered(model.remoteEntries),selection:$model.remoteSelection,
                    back:{model.goBack(remote:true)},forward:{model.goForward(remote:true)},up:{model.goUp(remote:true)},canBack:model.canBack(true),canForward:model.canForward(true),canUp:model.parentPath(true) != nil,locations:remotePlaces+model.visibleFavorites.filter{$0.deviceID != nil && !remotePlaces.map(\.1).contains($0.path)}.map{("★ "+$0.title,$0.path)},selectLocation:{model.quickLocation($0,remote:true)},
                    open:{model.open($0,remote:true)},copy:{model.copySelection($0,remote:true)},copyAcross:{model.copyToOtherPane($0,remote:true)},paste:{model.pasteSelection(intoRemote:true)},canPaste:model.canPaste(true),createFolder:{prompt(true)},rename:{prompt(true,entry:$0)},inspect:{infoEntry=$0;showInfo=true},reveal:nil,preview:{model.preview($0,remote:true)},remove:{promptRemove($0,remote:true)},freeSpace:model.remoteSpace,remote:true,allowDrag:!model.working && model.device != nil,allowDrop:!model.working && model.device != nil && !(model.transport=="MTP" && model.remoteDirectory=="/"),writer:{model.nativeWriter($0,remote:true)},internalDrag:{model.dragProvider($0,remote:true)},drop:{model.acceptDrop($0,intoRemote:true)})
            }
            HStack {
                Button{model.chooseLocal()} label:{Label("Choose Mac folder",systemImage:"folder")}.cordGlassButton()
                Toggle("Hidden files",isOn:$model.showHidden).toggleStyle(OpticalToggleStyle())
                Button {prompt(true)} label:{Label("New folder",systemImage:"folder.badge.plus")}.cordGlassButton().disabled(model.working || model.device==nil)
                Button {if let entry=model.remoteEntries.first(where:{model.remoteSelection.contains($0.id)}){prompt(true,entry:entry)}} label:{Image(systemName:"pencil")}.cordGlassButton().help("Rename selected Android item").disabled(model.working || model.remoteSelection.count != 1)
                Spacer()
                Picker("Kind",selection:$kindFilter){ForEach(FileKind.allCases){Text($0.rawValue).tag($0)}}.labelsHidden().frame(width:105)
                Button{showDeepSearch=true} label:{Image(systemName:"magnifyingglass.circle")}.cordGlassButton().help("Search subfolders").disabled(model.working)
                TextField("Filter files",text:$model.search).textFieldStyle(.plain).padding(.horizontal,12).padding(.vertical,7).frame(width:185).opticalGlass(radius:15)
            }.font(.callout)
            HStack(spacing:10){
                if !model.mounted {
                if model.selectedAndroidEntries.count==1 && !model.preparedFinderSelection && !model.mounted {
                    Label("Drag file to Finder",systemImage:"arrow.up.right.square").font(.callout)
                        .padding(.horizontal,12).padding(.vertical,7).opticalGlass(radius:13)
                        .onDrag{model.lazyFinderProvider()}
                        .disabled(model.working)
                        .help("Direct file-backed export; the receiver requests the data")
                } else {
                    FinderDragHandle(enabled:!model.working && model.device != nil && !model.remoteSelection.isEmpty,providers:model.selectedFinderWriters)
                        .frame(width:193,height:30)
                        .help(model.preparedFinderSelection ? "Drag the prepared local copies into Finder":"Drag selected items to Finder")
                }
                Button(model.preparedFinderSelection ? "Ready to drag ✓":"Prepare drag"){model.prepareFinderSelection()}
                    .cordGlassButton().disabled(model.working || model.remoteSelection.isEmpty || model.preparedFinderSelection || model.device==nil)
                    .help("Compatibility mode: copy to a temporary folder first, then drag actual files")
                }
                Button(model.mountStatus){model.toggleFinderMount()}.cordGlassButton().disabled(model.working || (model.device==nil && !model.mountOccupied)).help("Native Finder mount (read-only preview)")
                if model.mounted {
                    Text("Drag Android rows directly to your Mac").font(.caption).foregroundStyle(.secondary)
                }
                Menu("Export…"){
                    Button("Copy selected to Desktop"){model.exportSelectedToFinder(desktop:true)}
                    Button("Choose Finder folder…"){model.exportSelectedToFinder(desktop:false)}
                }.disabled(model.working || model.device==nil || model.remoteSelection.isEmpty).menuStyle(.borderlessButton).fixedSize()
                Spacer()
            }
            TransferPanel(model:model)
            #if DEBUG
            if let qa=ProcessInfo.processInfo.environment["CORD_LINK_QA_DEST"] {
                QAPromiseReceiver(destination:URL(fileURLWithPath:qa,isDirectory:true)).frame(height:38)
            }
            #endif

            HStack{Text("USB only · No account · No paid features").font(.caption2).foregroundStyle(.secondary);Spacer();Text("Developer Preview 0.8.0").font(.caption2).foregroundStyle(.secondary)}
        }
        .padding(22)
        .frame(minWidth:880,minHeight:620)
        .background {
            AppearanceBackdrop(settings:appearance.settings,wallpaper:appearance.wallpaper)
                .opacity(appearance.settings.mode == .custom ? 1:0.86)
                .ignoresSafeArea()
        }
        .modifier(NativeWindowMaterial())
        .preferredColorScheme(appearance.settings.scheme)
        .sheet(isPresented:$showAppearance) { AppearanceSettingsView(model:appearance) }
        .sheet(isPresented:$showPowerTools){PowerToolsSheet(model:model)}
        .sheet(isPresented:$showDeepSearch){DeepSearchView(model:model)}
        .onAppear {
            #if DEBUG
            if let qa=ProcessInfo.processInfo.environment["CORD_LINK_QA_LOCAL"] {model.localDirectory=qa}
            #endif
            model.loadLocal();model.discover()
        }
        .onChange(of:model.remoteSelection){_,_ in model.resolveSelectedMountURLs()}
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.environment["CORD_LINK_QA_AUTO_MOUNT"]=="1" {
                for _ in 0..<50 {
                    if model.device != nil && !model.working{model.toggleFinderMount();break}
                    try? await Task.sleep(for:.milliseconds(200))
                }
            }
            #endif
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(4))
                if Task.isCancelled {break}
                await model.detectWhenDisconnected()
            }
        }
        .alert(manage ?? "Android file",isPresented:$showManager) {
            TextField("Name",text:$enteredName)
            Button("Save"){
                if manageRemoteSide {
                    if let entry=manageEntry{model.remoteSelection=[entry.id]}
                    model.manageRemote(rename:manageEntry != nil,name:enteredName)
                } else if let entry=manageEntry {model.localRename(entry,enteredName)}
                else {model.localNewFolder(enteredName)}
            }
            Button("Cancel",role:.cancel){}
        } message:{Text("Existing names are never silently replaced.")}
        .alert(infoEntry?.name ?? "File Info",isPresented:$showInfo) {Button("Done",role:.cancel){}}
        message:{if let e=infoEntry {Text((e.directory ? "Folder" : pretty(e.size))+"\n"+e.path)}}
        .sheet(isPresented:Binding(get:{model.previewURL != nil},set:{if !$0{model.previewURL=nil;model.closePreview()}})) {
            if let url=model.previewURL {PreviewSheet(url:url){model.previewURL=nil;model.closePreview()}}
        }
        .confirmationDialog(removalRemote ? "Permanently remove selected Android items?" : "Move selected Mac items to Trash?",isPresented:$showRemove,titleVisibility:.visible){
            Button(removalRemote ? "Delete permanently":"Move to Trash",role:.destructive){model.removeItems(removalIDs,remote:removalRemote)}
            Button("Cancel",role:.cancel){}
        } message:{Text(removalRemote ? "Only files and empty folders can be deleted. This cannot be undone." : "These items can be restored from Finder Trash.")}

    }
}
@main @MainActor struct CordLinkApp: App {
    @StateObject private var appearance=AppearanceModel()
    var body:some Scene {
        WindowGroup("Cord Link"){ContentView(appearance:appearance)}
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width:1060,height:750)
    }
}
