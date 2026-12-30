import Foundation
import FileProvider
import AppKit

private func bridgeFailure(_ code:NSFileProviderError.Code)->NSError {
    NSError(domain:NSFileProviderErrorDomain,code:code.rawValue)
}
private func mountLocalError(_ text:String)->NSError{CordError(message:text) as NSError}
@MainActor final class CordMountHost:NSObject,CordMountHostProtocol {
    weak var model:TransferModel?
    let session:UUID
    let device:Device
    let root:String
    private var catalog:[String:MountedEntry]=[:]
    private var listingCache:[String:[MountedEntry]]=[:]
    private var copies:[String:(url:URL,size:Int64)]=[:]
    init(model:TransferModel,device:Device,session:UUID){
        self.model=model;self.device=device;self.session=session
        root=device.transport=="ADB" ? "/sdcard":"/"
        super.init()
    }
    var valid:Bool {model?.mountedSession==session && model?.device?.id==device.id}
    private func childEntries(_ path:String) async throws->[MountedEntry] {
        guard valid,let model else{throw bridgeFailure(.serverUnreachable)}
        guard path=="/" || catalog[path]?.directory==true else{throw bridgeFailure(.noSuchItem)}
        if model.working,let cached=listingCache[path]{return cached}
        for _ in 0..<120 where model.working {
            guard valid else{throw bridgeFailure(.serverUnreachable)}
            try await Task.sleep(for:.milliseconds(250))
        }
        guard valid,!model.working else{throw bridgeFailure(.serverUnreachable)}
        let actual=path=="/" ? root:path
        let result=try await model.mountedList(device,actual,session:session)
        guard valid else{throw bridgeFailure(.serverUnreachable)}
        let entries=(result.items ?? []).filter{!$0.name.hasPrefix(".") && (try? FolderCopier.validName($0.name)) != nil}.map {
            MountedEntry(name:$0.name,path:$0.path,parent:path,directory:$0.directory,size:$0.size)
        }
        guard entries.count<=50000 else{throw mountLocalError("Folder is too large for a single Finder enumeration.")}
        let current=Set(entries.map(\.path))
        for previous in listingCache[path] ?? [] where !current.contains(previous.path){catalog.removeValue(forKey:previous.path)}
        for e in entries{catalog[e.path]=e}
        listingCache[path]=entries
        return entries
    }
    nonisolated func list(_ path:String,reply:@escaping(Data?,NSError?)->Void){
        Task{@MainActor in do{reply(try JSONEncoder().encode(await childEntries(path)),nil)}catch{reply(nil,error as NSError)}}
    }
    nonisolated func lookup(_ path:String,reply:@escaping(Data?,NSError?)->Void){
        Task{@MainActor in
            guard valid,let item=catalog[path] else{reply(nil,bridgeFailure(.noSuchItem));return}
            do{reply(try JSONEncoder().encode(item),nil)}catch{reply(nil,error as NSError)}
        }
    }
    nonisolated func beginFetch(_ path:String,reply:@escaping(String?,NSNumber?,NSError?)->Void){
        Task{@MainActor [self] in
            guard valid,let model,let item=catalog[path],!item.directory,item.size>=0 else{reply(nil,nil,bridgeFailure(.noSuchItem));return}
            for _ in 0..<120 where !model.canEnqueueMountedFetch {
                guard valid else{reply(nil,nil,bridgeFailure(.serverUnreachable));return}
                try? await Task.sleep(for:.milliseconds(250))
            }
            guard valid,model.canEnqueueMountedFetch else{reply(nil,nil,bridgeFailure(.serverUnreachable));return}
            let entry=Entry(name:item.name,path:item.path,directory:false,size:item.size)
            let parent=item.parent=="/" ? root:item.parent
            do {
                let url=try model.freshMountedDestination(entry)
                model.enqueueMountedFetch(entry,sourceFolder:parent,device:device,session:session,destination:url){[weak self] error in
                    guard let self else{reply(nil,nil,bridgeFailure(.serverUnreachable));return}
                    if let error{self.removeOwned(url);reply(nil,nil,error as NSError);return}
                    guard self.valid else{self.removeOwned(url);reply(nil,nil,bridgeFailure(.serverUnreachable));return}
                    let token=UUID().uuidString
                    self.copies[token]=(url,item.size)
                    reply(token,NSNumber(value:item.size),nil)
                }
            }catch{reply(nil,nil,error as NSError)}
        }
    }
    nonisolated func readChunk(_ token:String,offset:NSNumber,length:NSNumber,reply:@escaping(Data?,NSError?)->Void){
        Task{@MainActor in
            guard valid,let copy=copies[token],offset.int64Value>=0,length.intValue>0,length.intValue<=1024*1024,offset.int64Value<=copy.size,Int64(length.intValue)<=copy.size-offset.int64Value else{reply(nil,bridgeFailure(.noSuchItem));return}
            let position=UInt64(offset.int64Value),amount=length.intValue
            do{
                let data=try await Task.detached(priority:.utility){
                    let handle=try FileHandle(forReadingFrom:copy.url);defer{try? handle.close()}
                    try handle.seek(toOffset:position)
                    let data=try handle.read(upToCount:amount) ?? Data()
                    guard data.count==amount else{throw bridgeFailure(.serverUnreachable)}
                    return data
                }.value
                reply(data,nil)
            }catch{reply(nil,error as NSError)}
        }
    }
    nonisolated func endFetch(_ token:String,reply:@escaping(NSError?)->Void){
        Task{@MainActor in if let copy=copies.removeValue(forKey:token){removeOwned(copy.url)};reply(nil)}
    }
    private func removeOwned(_ url:URL) {
        let directory=url.deletingLastPathComponent()
        guard directory.lastPathComponent.hasPrefix("CordLink-Finder-"),directory.deletingLastPathComponent().standardizedFileURL==FileManager.default.temporaryDirectory.standardizedFileURL else{return}
        try? FileManager.default.removeItem(at:directory)
    }
    func clear(){for copy in copies.values{removeOwned(copy.url)};copies.removeAll()}
}

@MainActor final class CordMountController{
    let domain:NSFileProviderDomain
    let bridge:CordMountHost
    private var connection:NSXPCConnection?
    private var manager:NSFileProviderManager?
    private var rootURL:URL?
    private var running=false
    private var urls:[String:URL]=[:]
    private var scoped:[URL]=[]
    var isConnected:Bool {connection != nil}
    init(model:TransferModel,device:Device,session:UUID) {
        domain=NSFileProviderDomain(identifier:NSFileProviderDomainIdentifier("cordlink-"+session.uuidString),displayName:"Cord Link · "+device.name)
        bridge=CordMountHost(model:model,device:device,session:session)
    }
    func start() async throws{
        try await NSFileProviderManager.add(domain)
        guard let manager=NSFileProviderManager(for:domain) else{throw bridgeFailure(.serverUnreachable)}
        self.manager=manager
        let root=try await manager.getUserVisibleURL(for:.rootContainer)
        rootURL=root
        // Keep the user in Cord Link. The system location opens only if
        // macOS still needs the user to enable this specific domain.
        let initial=try await NSFileProviderManager.domains()
        if initial.first(where:{$0.identifier==domain.identifier})?.userEnabled != true {
            NSWorkspace.shared.open(root)
        }
        running=true
        for _ in 0..<60{
            guard running,bridge.valid else{throw bridgeFailure(.serverUnreachable)}
            // macOS requires the user to enable the extension at first mount.
            let domains=try await NSFileProviderManager.domains()
            if domains.first(where:{$0.identifier==domain.identifier})?.userEnabled==true{
                do{
                    guard let service=try await manager.service(named:cordMountServiceName,for:.rootContainer) else{throw bridgeFailure(.serverUnreachable)}
                    let c:NSXPCConnection=try await withCheckedThrowingContinuation { continuation in
                        service.getFileProviderConnection{ connection,error in
                            if let connection{continuation.resume(returning:connection)}
                            else{continuation.resume(throwing:error ?? bridgeFailure(.serverUnreachable))}
                        }
                    }
                    c.exportedInterface=NSXPCInterface(with:CordMountHostProtocol.self)
                    c.exportedObject=bridge
                    c.remoteObjectInterface=NSXPCInterface(with:CordMountServiceProtocol.self)
                    c.invalidationHandler={[weak self] in Task{@MainActor in self?.connection=nil}}
                    c.resume()
                    connection=c
                    guard let remote=c.remoteObjectProxyWithErrorHandler({[weak c] _ in c?.invalidate()}) as? CordMountServiceProtocol else{throw bridgeFailure(.serverUnreachable)}
                    remote.connectHost{[weak c] error in if error != nil{c?.invalidate()}}
                    try await manager.signalEnumerator(for:.rootContainer)
                    return
                }catch{connection?.invalidate();connection=nil}
            }
            try await Task.sleep(for:.seconds(1))
        }
        throw mountLocalError("Enable the Cord Link location in Finder, then try mounting again.")
    }
    func resolve(_ entries:[Entry],parent:String) async {
        guard isConnected,let manager,let rootURL else{return}
        // Enumerate directory placeholders, not file contents. ADB paths are
        // relative to /sdcard; opaque MTP IDs use the system item URL.
        let parentURL:URL?
        if parent==bridge.root{parentURL=rootURL}
        else if bridge.device.transport=="ADB",parent.hasPrefix(bridge.root+"/"){
            let components=String(parent.dropFirst(bridge.root.count+1)).split(separator:"/").map(String.init)
            parentURL=components.allSatisfy{(try? FolderCopier.validName($0)) != nil} ? components.reduce(rootURL){$0.appendingPathComponent($1,isDirectory:true)}:nil
        }else{parentURL=try? await manager.getUserVisibleURL(for:.cordIdentifier(parent))}
        if let parentURL {
            _=try? await Task.detached(priority:.utility) {try FileManager.default.contentsOfDirectory(at:parentURL,includingPropertiesForKeys:nil,options:[])}.value
        }
        guard isConnected,bridge.valid else{return}
        for entry in entries.prefix(500) where urls[entry.path]==nil{
            // Only existing File Provider paths are offered as drag file URLs;
            // never create dummy placeholders in local directories.
            if let url=try? await manager.getUserVisibleURL(for:.cordIdentifier(entry.path)){
                if url.startAccessingSecurityScopedResource(){scoped.append(url)}
                urls[entry.path]=url
            }
        }
        #if DEBUG
        if let path=ProcessInfo.processInfo.environment["CORD_LINK_QA_DEST"] {
            let report=URL(fileURLWithPath:path).appendingPathComponent("resolved-mount-urls.txt")
            try? String(urls.count).write(to:report,atomically:true,encoding:.utf8)
        }
        #endif
    }
    func url(for entry:Entry)->URL? {guard isConnected,bridge.valid else{return nil};return urls[entry.path]}
    func stop() async throws{
        running=false
        connection?.invalidate();connection=nil
        scoped.forEach{$0.stopAccessingSecurityScopedResource()};scoped=[]
        urls=[:];rootURL=nil;bridge.clear()
        try await NSFileProviderManager.remove(domain)
    }
}
