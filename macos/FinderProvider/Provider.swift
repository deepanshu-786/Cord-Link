import Foundation
import FileProvider
import UniformTypeIdentifiers

private final class ReplyBox<T>: @unchecked Sendable {
    private let lock=NSLock()
    private var continuation:CheckedContinuation<T,Error>?
    init(_ c:CheckedContinuation<T,Error>){continuation=c}
    func finish(_ result:Result<T,Error>){let c=lock.withLock{let c=continuation;continuation=nil;return c};c?.resume(with:result)}
}
extension MountBridge{
    func request<T>(_ call:@escaping(CordMountHostProtocol,@escaping(Result<T,Error>)->Void)->Void) async throws->T{
        try await withCheckedThrowingContinuation{continuation in
            let box=ReplyBox(continuation)
            guard let host=host(errorHandler:{box.finish(.failure($0))}) else{box.finish(.failure(mountError(.serverUnreachable)));return}
            call(host){box.finish($0)}
        }
    }
    func entries(_ path:String) async throws->[MountedEntry]{
        let data:Data=try await request{host,finish in host.list(path){data,error in
            if let error{finish(.failure(error))}else if let data{finish(.success(data))}else{finish(.failure(mountError(.serverUnreachable)))}
        }}
        return try JSONDecoder().decode([MountedEntry].self,from:data)
    }
    func entry(_ path:String) async throws->MountedEntry{
        let data:Data=try await request{host,finish in host.lookup(path){data,error in
            if let error{finish(.failure(error))}else if let data{finish(.success(data))}else{finish(.failure(mountError(.noSuchItem)))}
        }}
        return try JSONDecoder().decode(MountedEntry.self,from:data)
    }
    func begin(_ path:String) async throws->(String,Int64){
        try await request{host,finish in host.beginFetch(path){token,size,error in
            if let error{finish(.failure(error))}else if let token,let size{finish(.success((token,size.int64Value)))}else{finish(.failure(mountError(.serverUnreachable)))}
        }}
    }
    func chunk(_ token:String,offset:Int64,length:Int) async throws->Data{
        try await request{host,finish in host.readChunk(token,offset:NSNumber(value:offset),length:NSNumber(value:length)){data,error in
            if let error{finish(.failure(error))}else if let data{finish(.success(data))}else{finish(.failure(mountError(.serverUnreachable)))}
        }}
    }
    func end(_ token:String){host(errorHandler:{_ in})?.endFetch(token){_ in}}
}
private func readOnly()->NSError{NSError(domain:NSCocoaErrorDomain,code:NSFileWriteNoPermissionError)}
final class CordMountedItem:NSObject,NSFileProviderItem{
    let itemIdentifier:NSFileProviderItemIdentifier
    let parentItemIdentifier:NSFileProviderItemIdentifier
    let filename:String
    let contentType:UTType
    let documentSize:NSNumber?
    let itemVersion:NSFileProviderItemVersion
    var capabilities:NSFileProviderItemCapabilities{[.allowsReading]}
    init(entry:MountedEntry,session:String){
        itemIdentifier = .cordIdentifier(entry.path)
        parentItemIdentifier = .cordIdentifier(entry.parent)
        filename=entry.name
        contentType=entry.directory ? .folder : (UTType(filenameExtension:(entry.name as NSString).pathExtension) ?? .data)
        documentSize=entry.directory ? nil : NSNumber(value:max(0,entry.size))
        let version=Data((session+"|"+entry.path+"|"+String(entry.size)).utf8)
        itemVersion=NSFileProviderItemVersion(contentVersion:version,metadataVersion:version)
    }
    init(special:NSFileProviderItemIdentifier,session:String){
        itemIdentifier=special;parentItemIdentifier = .rootContainer
        filename=special == .rootContainer ? "Android" : ".Trash"
        contentType = .folder;documentSize=nil
        let version=Data(session.utf8)
        itemVersion=NSFileProviderItemVersion(contentVersion:version,metadataVersion:version)
    }
}
final class MountEnumerator:NSObject,NSFileProviderEnumerator {
    let bridge:MountBridge
    let container:NSFileProviderItemIdentifier
    let session:String
    private static let lock=NSLock()
    private static var snapshots:[String:(NSFileProviderSyncAnchor,Set<NSFileProviderItemIdentifier>)]=[:]
    private var key:String {session+"|"+container.rawValue}
    init(_ bridge:MountBridge,_ container:NSFileProviderItemIdentifier,_ session:String){self.bridge=bridge;self.container=container;self.session=session}
    func invalidate(){}
    private func listing() async throws->[CordMountedItem] {
        if container == .workingSet || container == .trashContainer{return []}
        guard let path=container.cordPath else{throw mountError(.noSuchItem)}
        return try await bridge.entries(path).map{CordMountedItem(entry:$0,session:session)}
    }
    private func save(_ items:[CordMountedItem])->NSFileProviderSyncAnchor {
        let anchor=NSFileProviderSyncAnchor(Data(UUID().uuidString.utf8))
        Self.lock.withLock{if Self.snapshots.count>2000{Self.snapshots.removeAll()};Self.snapshots[key]=(anchor,Set(items.map(\.itemIdentifier)))}
        return anchor
    }
    func enumerateItems(for observer:NSFileProviderEnumerationObserver,startingAt page:NSFileProviderPage){
        Task{do{let list=try await listing();_ = save(list);observer.didEnumerate(list);observer.finishEnumerating(upTo:nil)}catch{observer.finishEnumeratingWithError(error)}}
    }
    func enumerateChanges(for observer:NSFileProviderChangeObserver,from syncAnchor:NSFileProviderSyncAnchor){
        Task{do{
            guard let snapshot=Self.lock.withLock({Self.snapshots[key]}),snapshot.0==syncAnchor else{throw mountError(.syncAnchorExpired)}
            let old=snapshot.1
            let items=try await listing(),ids=Set(items.map(\.itemIdentifier)),next=save(items)
            observer.didUpdate(items)
            observer.didDeleteItems(withIdentifiers:Array(old.subtracting(ids)))
            observer.finishEnumeratingChanges(upTo:next,moreComing:false)
        }catch{observer.finishEnumeratingWithError(error)}}
    }
    func currentSyncAnchor(completionHandler:@escaping(NSFileProviderSyncAnchor?)->Void){
        completionHandler(Self.lock.withLock{
            if let value=Self.snapshots[key]{return value.0}
            let anchor=NSFileProviderSyncAnchor(Data(UUID().uuidString.utf8))
            Self.snapshots[key]=(anchor,[])
            return anchor
        })
    }
}
@objc(CordLinkMountedProvider) final class CordLinkMountedProvider:NSObject,NSFileProviderReplicatedExtension,NSFileProviderServicing{
    let domain:NSFileProviderDomain
    let bridge=MountBridge()
    required init(domain:NSFileProviderDomain){self.domain=domain;super.init()}
    func invalidate(){bridge.invalidate()}
    func supportedServiceSources(for itemIdentifier:NSFileProviderItemIdentifier,completionHandler:@escaping([NSFileProviderServiceSource]?,Error?)->Void)->Progress{
        completionHandler(itemIdentifier == .rootContainer ? [bridge]:[],nil);return Progress(totalUnitCount:1)
    }
    func item(for identifier:NSFileProviderItemIdentifier,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,Error?)->Void)->Progress{
        let progress=Progress(totalUnitCount:1)
        if identifier == .rootContainer || identifier == .trashContainer{completionHandler(CordMountedItem(special:identifier,session:domain.identifier.rawValue),nil);return progress}
        Task{do{
            guard let path=identifier.cordPath else{throw mountError(.noSuchItem)}
            completionHandler(CordMountedItem(entry:try await bridge.entry(path),session:domain.identifier.rawValue),nil)
        }catch{completionHandler(nil,error)}}
        return progress
    }
    func fetchContents(for itemIdentifier:NSFileProviderItemIdentifier,version requestedVersion:NSFileProviderItemVersion?,request:NSFileProviderRequest,completionHandler:@escaping(URL?,NSFileProviderItem?,Error?)->Void)->Progress{
        let progress=Progress(totalUnitCount:1)
        Task{
            var temp:URL?,token:String?
            defer{if let token{bridge.end(token)}}
            do{
                guard let path=itemIdentifier.cordPath,path != "/",let manager=NSFileProviderManager(for:domain) else{throw mountError(.noSuchItem)}
                let item=try await bridge.entry(path)
                guard !item.directory else{throw mountError(.noSuchItem)}
                let fetch=try await bridge.begin(path);token=fetch.0
                guard fetch.1==item.size,fetch.1>=0 else{throw mountError(.versionNoLongerAvailable)}
                progress.totalUnitCount=max(1,fetch.1)
                let file=try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
                temp=file
                guard FileManager.default.createFile(atPath:file.path,contents:nil) else{throw readOnly()}
                let handle=try FileHandle(forWritingTo:file)
                defer{try? handle.close()}
                var offset:Int64=0
                while offset<fetch.1{
                    if progress.isCancelled{throw CocoaError(.userCancelled)}
                    let length=Int(min(1024*1024,fetch.1-offset))
                    let data=try await bridge.chunk(fetch.0,offset:offset,length:length)
                    guard data.count==length else{throw mountError(.serverUnreachable)}
                    try handle.write(contentsOf:data);offset+=Int64(data.count);progress.completedUnitCount=offset
                }
                try handle.synchronize()
                progress.completedUnitCount=progress.totalUnitCount
                temp=nil
                completionHandler(file,CordMountedItem(entry:item,session:domain.identifier.rawValue),nil)
            }catch{if let temp{try? FileManager.default.removeItem(at:temp)};completionHandler(nil,nil,error)}
        }
        return progress
    }
    func enumerator(for containerItemIdentifier:NSFileProviderItemIdentifier,request:NSFileProviderRequest)throws->NSFileProviderEnumerator{
        MountEnumerator(bridge,containerItemIdentifier,domain.identifier.rawValue)
    }
    func createItem(basedOn itemTemplate:NSFileProviderItem,fields:NSFileProviderItemFields,contents url:URL?,options:NSFileProviderCreateItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress{
        completionHandler(nil,[],false,readOnly());return Progress(totalUnitCount:1)
    }
    func modifyItem(_ item:NSFileProviderItem,baseVersion version:NSFileProviderItemVersion,changedFields:NSFileProviderItemFields,contents newContents:URL?,options:NSFileProviderModifyItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress{
        completionHandler(nil,[],false,readOnly());return Progress(totalUnitCount:1)
    }
    func deleteItem(identifier:NSFileProviderItemIdentifier,baseVersion:NSFileProviderItemVersion,options:NSFileProviderDeleteItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(Error?)->Void)->Progress{
        completionHandler(readOnly());return Progress(totalUnitCount:1)
    }
}
