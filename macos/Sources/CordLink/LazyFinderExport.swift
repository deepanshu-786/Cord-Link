import AppKit
import Foundation
import UniformTypeIdentifiers
import OSLog

private let exportLog=Logger(subsystem:"com.cordlink.desktop",category:"FinderDrag")

/// Independent file-backed representation for Finder and other apps. The
/// destination requests the URL lazily; Android bytes are copied once by the
/// regular verified queue. Finder subsequently copies the local staged file.
final class LazyFinderExport:@unchecked Sendable {
    let entry:Entry
    private let start:@MainActor (@escaping (Result<URL,Error>)->Void)->Void
    private let lock=NSLock()
    private var waiting:[(URL?,Bool,Error?)->Void]=[]
    private var result:Result<URL,Error>?
    private var started=false
    let progress:Progress
    init(entry:Entry,start:@escaping @MainActor (@escaping (Result<URL,Error>)->Void)->Void){
        self.entry=entry;self.start=start;progress=Progress(totalUnitCount:max(1,entry.size))
    }
    func itemProvider()->NSItemProvider {
        let item=NSItemProvider();item.suggestedName=entry.name
        let type:UTType=entry.directory ? .folder : (UTType(filenameExtension:(entry.name as NSString).pathExtension) ?? .data)
        let supported=type.conforms(to:.data) || type.conforms(to:.directory) ? type:.data
        item.registerFileRepresentation(forTypeIdentifier:supported.identifier,fileOptions:[],visibility:.all){[self] completion in
            self.request(completion);return self.progress
        }
        // An unknown type must still be offered as a generic file.
        if !entry.directory && supported.identifier != UTType.data.identifier{
            item.registerFileRepresentation(forTypeIdentifier:UTType.data.identifier,fileOptions:[],visibility:.all){[self] completion in
                self.request(completion);return self.progress
            }
        }
        return item
    }
    private func request(_ completion:@escaping (URL?,Bool,Error?)->Void){
        lock.lock()
        if let result {lock.unlock();deliver(result,to:completion);return}
        waiting.append(completion)
        let launch = !started;started=true;lock.unlock()
        if launch{
            exportLog.info("File representation requested by drop receiver")
            Task{@MainActor in self.start{[self] outcome in finish(outcome)}}
        }
    }
    private func finish(_ outcome:Result<URL,Error>){
        let callbacks=lock.withLock{result=outcome;let calls=waiting;waiting=[];return calls}
        if case .success=outcome{progress.completedUnitCount=progress.totalUnitCount}
        for call in callbacks{deliver(outcome,to:call)}
    }
    private func deliver(_ outcome:Result<URL,Error>,to completion:@escaping (URL?,Bool,Error?)->Void){
        DispatchQueue.global(qos:.utility).async{
            switch outcome{
            case .success(let url): completion(url,false,nil)
            case .failure(let error): completion(nil,false,error)
            }
        }
    }
}
