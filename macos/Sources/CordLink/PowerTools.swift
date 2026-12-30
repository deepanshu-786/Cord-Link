import SwiftUI
import Foundation
import AppKit

enum ConflictPolicy: String, CaseIterable, Identifiable {
    case stop="Stop", skip="Skip existing", keepBoth="Keep both"
    var id: String { rawValue }
}
enum SafeNames {
    static func key(_ name:String)->String {name.precomposedStringWithCanonicalMapping.lowercased()}
    static func destination(_ name:String, directory:Bool, existing:[String], policy:ConflictPolicy)->String? {
        let used=Set(existing.map(key))
        guard used.contains(key(name)) else{return name}
        if policy == .skip {return nil}
        if policy == .stop {return name}
        let ext=directory ? "" : (name as NSString).pathExtension
        let base=ext.isEmpty ? name : (name as NSString).deletingPathExtension
        for i in 2...10001 {
            let candidate=base+" (\(i))"+(ext.isEmpty ? "" : "."+ext)
            if !used.contains(key(candidate)) {return candidate}
        }
        return nil
    }
}
struct FolderComparison {
    let localOnly:[Entry]
    let remoteOnly:[Entry]
    let sameName:Int
    let differentMetadata:Int
    init(local:[Entry],remote:[Entry]) {
        let l=Dictionary(grouping:local,by:{SafeNames.key($0.name)})
        let r=Dictionary(grouping:remote,by:{SafeNames.key($0.name)})
        localOnly=local.filter{r[SafeNames.key($0.name)]==nil}
        remoteOnly=remote.filter{l[SafeNames.key($0.name)]==nil}
        let overlap=Set(l.keys).intersection(r.keys)
        sameName=overlap.count
        differentMetadata=overlap.filter{key in
            guard let a=l[key],let b=r[key],a.count==1,b.count==1 else{return true}
            return a[0].directory != b[0].directory || a[0].size != b[0].size
        }.count
    }
}
struct TransferReceipt:Codable,Identifiable {
    var id=UUID()
    let date:Date
    let name:String
    let upload:Bool
    let device:String
    let status:String
    let bytes:Int64
    let verified:Bool
}
struct FavoriteFolder:Codable,Hashable,Identifiable {
    let path:String
    let deviceID:String?
    var id:String {(deviceID ?? "mac")+"|"+path}
    var title:String {(path as NSString).lastPathComponent.isEmpty ? path:(path as NSString).lastPathComponent}
}
func etaLabel(total:Int64,completed:Int64,rate:Double?)->String? {
    guard total>completed,let rate,rate.isFinite,rate>0 else{return nil}
    let seconds=Double(total-completed)/rate
    guard seconds.isFinite,seconds<365*86400 else{return nil}
    let f=DateComponentsFormatter();f.allowedUnits=[.hour,.minute,.second];f.unitsStyle = .abbreviated;f.maximumUnitCount=2
    return f.string(from:max(1,seconds)).map{"~"+$0+" left"}
}
struct PowerToolsSheet:View {
    @ObservedObject var model:TransferModel
    @Environment(\.dismiss) private var dismiss
    @State private var macPath=""
    @State private var phonePath=""
    private var compare:FolderComparison {model.folderComparison}
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {Label("Power tools",systemImage:"bolt.circle").font(.title2.bold());Spacer();Button("Done"){dismiss()}.cordGlassButton()}
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    VStack(alignment:.leading,spacing:8) {
                        Text("Transfer protection").font(.headline)
                        Picker("When a name already exists",selection:$model.conflictPolicy){ForEach(ConflictPolicy.allCases){p in Text(p.rawValue).tag(p)}}.pickerStyle(.menu)
                        Text("Keep both creates a new numbered name. Skip never replaces a file. Stop pauses the queue.").font(.caption).foregroundStyle(.secondary)
                        Toggle("Verify ADB copies using SHA-256",isOn:$model.verifyCopies).toggleStyle(OpticalToggleStyle())
                        Text("Checks source and staged target before final commit. Slower but detects corruption even when sizes match. MTP uses size checks only.").font(.caption).foregroundStyle(.secondary)
                    }.padding(12).cordGlass()
                    VStack(alignment:.leading,spacing:8) {
                        Text("Compare open folders").font(.headline)
                        if !model.canCompare {
                            Text("Connect Android and wait for folder listings.").foregroundStyle(.secondary)
                        } else {
                            Text("\(compare.localOnly.count) Mac only · \(compare.remoteOnly.count) Android only · \(compare.sameName) shared names")
                            Text("\(compare.differentMetadata) shared names differ by type or size. Name/size only; follows Hidden files setting. No recursive comparison or content hash.").font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("Copy missing to Android (\(compare.localOnly.count))"){model.copyMissing(upload:true);dismiss()}.disabled(compare.localOnly.isEmpty || model.remoteDirectory=="/").cordGlassButton()
                                Button("Copy missing to Mac (\(compare.remoteOnly.count))"){model.copyMissing(upload:false);dismiss()}.disabled(compare.remoteOnly.isEmpty || model.remoteDirectory=="/").cordGlassButton()
                            }
                        }
                    }.padding(12).cordGlass()
                    VStack(alignment:.leading,spacing:8) {
                        Text("Go to folder & favorites").font(.headline)
                        HStack{TextField("Mac folder path",text:$macPath);Button("Go"){model.goToPath(macPath,remote:false);dismiss()}.disabled(macPath.isEmpty)}
                        HStack{TextField("/sdcard/…",text:$phonePath);Button("Go"){model.goToPath(phonePath,remote:true);dismiss()}.disabled(phonePath.isEmpty || model.device==nil || model.transport != "ADB" || model.working)}
                        HStack {
                            Button("Star Mac folder"){model.favoriteCurrent(remote:false)}
                            Button("Star Android folder"){model.favoriteCurrent(remote:true)}.disabled(model.device==nil || model.transport != "ADB")
                        }
                        ForEach(model.visibleFavorites){f in
                            HStack{Image(systemName:"star.fill").foregroundStyle(.secondary);Button(f.title){model.goToPath(f.path,remote:f.deviceID != nil);dismiss()}.buttonStyle(.plain).help(f.path);Spacer();Text(f.deviceID==nil ? "Mac":"Android").font(.caption);Button{model.removeFavorite(f)}label:{Image(systemName:"xmark.circle")}.buttonStyle(.plain)}
                        }
                    }.padding(12).cordGlass()
                    VStack(alignment:.leading,spacing:8) {
                        HStack{Text("Transfer history").font(.headline);Spacer();Button("Export CSV"){model.exportHistory()}.disabled(model.receipts.isEmpty);Button("Clear"){model.clearHistory()}.disabled(model.receipts.isEmpty)}
                        if model.receipts.isEmpty {Text("Finished and failed transfers will appear here.").font(.caption).foregroundStyle(.secondary)}
                        ForEach(model.receipts.prefix(100)){r in
                            HStack{Image(systemName:r.upload ? "arrow.up.right":"arrow.down.left");VStack(alignment:.leading){Text(r.name).lineLimit(1);Text(r.status+(r.verified ? " · SHA-256 verified":"")).font(.caption).foregroundStyle(.secondary).lineLimit(2)};Spacer();VStack(alignment:.trailing){Text(pretty(r.bytes));Text(r.date,style:.relative).font(.caption).foregroundStyle(.secondary)}}.font(.callout)
                        }
                    }.padding(12).cordGlass()
                }
            }
        }.padding(20).frame(width:690,height:640)
    }
}
