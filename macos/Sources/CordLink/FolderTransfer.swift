import Foundation
import UniformTypeIdentifiers
import AppKit

struct PaneDrag: Codable {
    static let type = UTType(exportedAs:"com.cordlink.desktop.pane-drag")
    let nonce: UUID
    let remote: Bool
    let folder: String
    let paths: [String]
    func provider() -> NSItemProvider {
        let p=NSItemProvider()
        if let data=try? JSONEncoder().encode(self) {
            p.registerDataRepresentation(forTypeIdentifier:Self.type.identifier,visibility:.ownProcess) { completion in
                completion(data,nil); return nil
            }
        }
        return p
    }
}
extension NSItemProvider {
    func cordData(_ type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data,Error>) in
            _=loadDataRepresentation(forTypeIdentifier:type) { data,error in
                if let data { c.resume(returning:data) }
                else { c.resume(throwing:error ?? CordError(message:"Unreadable drag item")) }
            }
        }
    }
    func cordFileURL() async throws -> URL {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL,Error>) in
            loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil) { item,error in
                if let u=item as? URL,u.isFileURL {c.resume(returning:u)}
                else if let data=item as? Data,let u=URL(dataRepresentation:data,relativeTo:nil),u.isFileURL {c.resume(returning:u)}
                else {c.resume(throwing:error ?? CordError(message:"Only Mac files and folders can be dropped"))}
            }
        }
    }
}
struct CopyTree: Sendable {
    let entry: Entry
    let children: [CopyTree]
    let bytes: Int64
}
struct FolderResult {
    let bytes: Int64
    let seconds: Double
}
func speedLabel(_ bytesPerSecond: Double?) -> String {
    guard let rate=bytesPerSecond,rate.isFinite,rate>=0 else {return "— Mbps"}
    let mbps=rate*8/1_000_000
    return mbps>=1000 ? String(format:"%.2f Gbps",mbps/1000) : String(format:"%.1f Mbps",mbps)
}
@MainActor final class FolderCopier {
    let run: EngineRun
    let job: TransferJob
    let adbPath: String?
    let update: @MainActor (Int64,Int64?) -> Void
    private var count=0
    private var seen=Set<String>()
    private var copied:Int64=0
    private var total:Int64=0
    init(run:EngineRun,job:TransferJob,adbPath:String?,update:@escaping @MainActor (Int64,Int64?)->Void) {
        self.run=run;self.job=job;self.adbPath=adbPath;self.update=update
    }
    private var adb:Bool {job.device.transport=="ADB"}
    private var serial:String {job.device.serial}
    private var tool:String {adb ? "cord-engine":"cord-mtp"}
    private func remote(_ args:[String], progress:@escaping @Sendable (EngineEvent)->Void={_ in}) async throws -> EngineEvent {
        try run.checkCancellation()
        return try await run.call(tool:tool,args:args,adbPath:adbPath,onProgress:progress)
    }
    static func validName(_ name:String) throws {
        guard !name.isEmpty,name != ".",name != "..",!name.contains("/"),!name.contains("\0") else {throw CordError(message:"Unsupported file or folder name")}
    }
    nonisolated static func localEntry(_ url:URL) throws -> Entry {
        guard url.isFileURL else {throw CordError(message:"Only local files are supported")}
        let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey])
        guard v.isSymbolicLink != true,v.isRegularFile==true || v.isDirectory==true else {
            throw CordError(message:"Symbolic links and special files are not copied: \(url.lastPathComponent)")
        }
        return Entry(name:url.lastPathComponent,path:url.path,directory:v.isDirectory==true,size:v.isDirectory==true ? 0 : Int64(v.fileSize ?? 0))
    }
    private func remoteList(_ path:String) async throws -> [Entry] {
        try await remote([adb ? "adb-list":"list",serial,path]).items ?? []
    }
    private func scan(_ e:Entry,depth:Int=0) async throws -> CopyTree {
        try run.checkCancellation();try Self.validName(e.name)
        count+=1
        guard count<=200_000,depth<=128 else {throw CordError(message:"Folder exceeds safe scan limit")}
        if !e.directory {
            guard e.size>=0 else {throw CordError(message:"Unknown or invalid file size")}
            return CopyTree(entry:e,children:[],bytes:e.size)
        }
        guard seen.insert(e.path).inserted else {throw CordError(message:"Folder loop detected")}
        let entries:[Entry]
        if job.upload {
            let path=e.path
            entries=try await Task.detached(priority:.utility) {
                let url=URL(fileURLWithPath:path)
                guard try Self.localEntry(url).directory else {throw CordError(message:"Source folder changed")}
                return try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]).map(Self.localEntry)
            }.value
        } else {entries=try await remoteList(e.path)}
        var children:[CopyTree]=[],size:Int64=0
        for item in entries {
            let child=try await scan(item,depth:depth+1)
            let (n,overflow)=size.addingReportingOverflow(child.bytes)
            guard !overflow else {throw CordError(message:"Folder too large")}
            size=n;children.append(child)
        }
        return CopyTree(entry:e,children:children,bytes:size)
    }
    private func mkdirRemote(_ parent:String,_ name:String) async throws -> String {
        try Self.validName(name)
        let event=try await remote([adb ? "adb-mkdir":"mkdir",serial,parent,name])
        guard let path=event.path,!path.isEmpty else {throw CordError(message:"Folder creation returned no identifier")}
        return path
    }
    private func mkdirLocal(_ url:URL) async throws {
        try run.checkCancellation()
        try await Task.detached(priority:.utility) {
            try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        }.value
    }
    private func copyFile(_ node:CopyTree,remoteParent:String,localParent:URL) async throws {
        let e=node.entry
        let args:[String]
        if job.upload {
            args=adb ? ["adb-push",serial,e.path,remoteParent+"/"+e.name] : ["push",serial,e.path,remoteParent,e.name]
        } else {
            let dest=localParent.appendingPathComponent(e.name).path
            args=[adb ? "adb-pull":"pull",serial,e.path,dest]
        }
        let base=copied, expected=node.bytes, all=total
        let result=try await remote(args) { [weak self] event in
            Task { @MainActor in self?.update(base+min(max(0,event.bytes ?? 0),expected),all) }
        }
        guard result.bytes==expected else {throw CordError(message:"File size changed during transfer: \(e.name)")}
        copied+=expected;update(copied,total)
    }
    private func upload(_ tree:CopyTree,to parent:String) async throws {
        for child in tree.children {
            try run.checkCancellation()
            if child.entry.directory {let path=try await mkdirRemote(parent,child.entry.name);try await upload(child,to:path)}
            else {try await copyFile(child,remoteParent:parent,localParent:URL(fileURLWithPath:"/"))}
        }
    }
    private func download(_ tree:CopyTree,to parent:URL) async throws {
        for child in tree.children {
            try run.checkCancellation()
            if child.entry.directory {
                let path=parent.appendingPathComponent(child.entry.name,isDirectory:true)
                try await mkdirLocal(path);try await download(child,to:path)
            } else {try await copyFile(child,remoteParent:"",localParent:parent)}
        }
    }
    func perform() async throws -> FolderResult {
        let tree=try await scan(job.entry)
        total=tree.bytes;update(0,total)
        if job.upload {
            let storage=try? await remote([adb ? "adb-storage":"storage",serial,job.remoteDirectory])
            if let available=storage?.available,available<total {throw CordError(message:"Not enough free space on Android")}
        } else {
            let values=try? URL(fileURLWithPath:job.localDirectory).resourceValues(forKeys:[.volumeAvailableCapacityKey])
            if let available=values?.volumeAvailableCapacity,Int64(available)<total {throw CordError(message:"Not enough free space on Mac")}
        }
        let start=ProcessInfo.processInfo.systemUptime
        let stageName="CordLink-\(UUID().uuidString).partial"
        if job.upload {
            let parent=job.remoteDirectory
            guard !(try await remoteList(parent)).contains(where:{$0.name==job.finalName}) else {throw CordError(message:"Destination folder exists; nothing was overwritten")}
            let staged=try await mkdirRemote(parent,stageName)
            do {
                try await upload(tree,to:staged);try run.checkCancellation()
                _=try await remote([adb ? "adb-rename":"rename",serial,staged,job.finalName])
            } catch {throw CordError(message:"\(error.localizedDescription). Partial folder retained as \(stageName) on Android.")}
        } else {
            let parent=URL(fileURLWithPath:job.localDirectory,isDirectory:true)
            let dest=parent.appendingPathComponent(job.finalName,isDirectory:true)
            guard !FileManager.default.fileExists(atPath:dest.path) else {throw CordError(message:"Destination folder exists; nothing was overwritten")}
            let staged=parent.appendingPathComponent(stageName,isDirectory:true)
            try await mkdirLocal(staged)
            do {
                try await download(tree,to:staged);try run.checkCancellation()
                // FileManager refuses an existing destination, including a competing folder.
                try await Task.detached(priority:.utility) {
                    try FileManager.default.moveItem(at:staged,to:dest)
                }.value
            } catch {throw CordError(message:"\(error.localizedDescription). Partial folder retained as \(stageName) on Mac.")}
        }
        return FolderResult(bytes:copied,seconds:max(0.001,ProcessInfo.processInfo.systemUptime-start))
    }
}
