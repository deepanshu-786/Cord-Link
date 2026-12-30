import Foundation
import SwiftUI

enum FileKind:String,CaseIterable,Identifiable {
    case all="All", folders="Folders", images="Photos", videos="Videos", audio="Audio", documents="Documents", archives="Archives", apk="APKs"
    var id:String{rawValue}
    func matches(_ entry:Entry)->Bool {
        if self == .all{return true}
        if self == .folders{return entry.directory}
        guard !entry.directory else{return false}
        let ext=(entry.name as NSString).pathExtension.lowercased()
        switch self {
        case .images:return ["jpg","jpeg","png","heic","heif","webp","gif","dng","raw","tiff","bmp","avif"].contains(ext)
        case .videos:return ["mp4","mkv","mov","avi","webm","m4v","3gp","mts","m2ts"].contains(ext)
        case .audio:return ["mp3","wav","aac","m4a","flac","ogg","opus","aiff","wma"].contains(ext)
        case .documents:return ["pdf","doc","docx","xls","xlsx","ppt","pptx","txt","rtf","md","csv","pages","numbers","key","epub"].contains(ext)
        case .archives:return ["zip","rar","7z","tar","gz","xz","bz2","tgz"].contains(ext)
        case .apk:return ["apk","apks","xapk","aab"].contains(ext)
        default:return false
        }
    }
}
struct SearchHit:Identifiable,Sendable {
    let entry:Entry
    let parent:String
    let displayParent:String
    var id:String{entry.path}
}
struct SearchResults:Sendable {
    let hits:[SearchHit]
    let visited:Int
    let folders:Int
    let inaccessible:Int
    let limited:Bool
}
enum DeepSearch {
    static func scan(root:String,displayRoot:String,query:String,kind:FileKind,hidden:Bool,run:EngineRun,read:@escaping @Sendable(String) async throws -> [Entry]) async throws -> SearchResults {
        var queue=[(root,displayRoot,0)], cursor=0, seen=Set<String>(), hits:[SearchHit]=[],visited=0,errors=0,limited=false
        let q=query.trimmingCharacters(in:.whitespacesAndNewlines)
        while cursor<queue.count {
            try run.checkCancellation()
            if cursor>=500 || visited>=100_000 || hits.count>=500 {limited=true;break}
            let (directory,display,depth)=queue[cursor];cursor+=1
            if !seen.insert(directory).inserted{continue}
            let items:[Entry]
            do {items=try await read(directory)} catch {try run.checkCancellation();if cursor==1{throw error};errors+=1;continue}
            for e in items {
                try run.checkCancellation()
                visited+=1
                if visited>100_000 || hits.count>=500 {limited=true;break}
                if !hidden && e.name.hasPrefix("."){continue}
                if kind.matches(e) && (q.isEmpty || e.name.localizedCaseInsensitiveContains(q)){hits.append(SearchHit(entry:e,parent:directory,displayParent:display))}
                if e.directory {
                    if depth<64 && queue.count<500 {queue.append((e.path,display+"/"+e.name,depth+1))}
                    else{limited=true}
                }
            }
        }
        return SearchResults(hits:hits,visited:min(100_000,visited),folders:seen.count,inaccessible:errors,limited:limited)
    }
}
struct DeepSearchView:View {
    @ObservedObject var model:TransferModel
    @State private var query=""
    @State private var kind=FileKind.all
    @State private var remote=true
    @State private var selected=Set<String>()
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:10){
            HStack{Label("Search subfolders",systemImage:"magnifyingglass").font(.title2.bold());Spacer();Button("Done"){dismiss()}.disabled(model.searchRunning).cordGlassButton()}
            HStack {
                Picker("Search in",selection:$remote){Text("Android").tag(true);Text("Mac").tag(false)}.pickerStyle(.segmented).frame(width:240).disabled(model.searchRunning)
                Picker("Kind",selection:$kind){ForEach(FileKind.allCases){Text($0.rawValue).tag($0)}}.disabled(model.searchRunning)
            }
            Text(remote ? model.displayPath(true):model.displayPath(false)).lineLimit(1).font(.caption.monospaced()).foregroundStyle(.secondary)
            HStack{
                TextField("Name contains…",text:$query).onSubmit{start()}.disabled(model.searchRunning)
                if model.searchRunning{ProgressView().controlSize(.small);Button("Cancel",action:model.cancel).cordGlassButton()}
                else{Button("Search",action:start).disabled(model.working || (remote && model.device==nil) || (query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && kind == .all)).cordGlassButton()}
            }
            if let result=model.deepResults {
                Text("\(result.hits.count) matches · \(result.visited) examined · \(result.folders) folders"+(result.inaccessible>0 ? " · \(result.inaccessible) skipped folders":"")+(result.limited ? " · limit reached; narrow search":"")).font(.caption).foregroundStyle(.secondary)
                List(result.hits,selection:$selected){hit in
                    HStack{Image(systemName:hit.entry.directory ? "folder.fill":"doc");VStack(alignment:.leading){Text(hit.entry.name).lineLimit(1);Text(hit.displayParent).font(.caption2).foregroundStyle(.secondary).lineLimit(1)};Spacer();Text(hit.entry.directory ? "Folder":pretty(hit.entry.size)).foregroundStyle(.secondary)}.tag(hit.id)
                }
                HStack{
                    Button("Open containing folder"){
                        if let hit=result.hits.first(where:{selected.contains($0.id)}){model.openSearchParent(hit);dismiss()}
                    }.disabled(selected.count != 1 || model.searchRunning).cordGlassButton()
                    Spacer()
                    Button("Copy results to other pane"){
                        model.copySearchResults(selected);dismiss()
                    }.disabled(selected.isEmpty || model.searchRunning || model.device==nil).cordGlassButton()
                }
            }else{
                Spacer();Text(model.searchRunning ? "Scanning selected folder and its subfolders…":"Find files by name or category within the current folder. No indexing service or cloud required.").foregroundStyle(.secondary);Spacer()
            }
            Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }.padding(20).frame(width:680,height:600)
        .onAppear{remote=model.device != nil;model.deepResults=nil}
        .onChange(of:remote){_,_ in if !model.searchRunning {model.deepResults=nil;selected=[]}}
        .interactiveDismissDisabled(model.searchRunning)
    }
    private func start(){selected=[];model.startDeepSearch(remote:remote,query:query,kind:kind)}
}
