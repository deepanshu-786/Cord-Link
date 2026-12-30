import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OSLog
private let nativeDragLog=Logger(subsystem:"com.cordlink.desktop",category:"FinderDrag")

/// AppKit handles selection, mouse double-click, keyboard and drag gestures in
/// one table rather than competing SwiftUI gestures on individual name cells.
struct NativeFileTable:NSViewRepresentable {
    let entries:[Entry]
    @Binding var selection:Set<String>
    let remote:Bool
    let open:(Entry)->Void
    let preview:(Entry)->Void
    let copy:(Set<String>)->Void
    let copyAcross:(Set<String>)->Void
    let paste:()->Void
    let canPaste:Bool
    let createFolder:()->Void
    let rename:(Entry)->Void
    let inspect:(Entry)->Void
    let reveal:((Entry)->Void)?
    let remove:(Set<String>)->Void
    let writer:(Entry)->NSPasteboardWriting?
    let internalDrag:(Entry)->NSItemProvider
    let drop:([NSItemProvider])->Bool
    let allowDrag:Bool
    let allowDrop:Bool
    class Table:NSTableView {
        var onKey:((NSEvent)->Bool)?
        var contextMenuAt:((Int)->NSMenu?)?
        var dragSnapshot:[NSItemProvider]=[]
        var dragRemote=false
        override func keyDown(with event:NSEvent) {if onKey?(event) != true{super.keyDown(with:event)}}
        override func menu(for event:NSEvent)->NSMenu? {
            let r=row(at:convert(event.locationInWindow,from:nil))
            return contextMenuAt?(r)
        }
    }
    func makeCoordinator()->Coordinator {Coordinator(self)}
    func makeNSView(context:Context)->NSScrollView {
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false;scroll.borderType = .noBorder
        let table=Table();table.delegate=context.coordinator;table.dataSource=context.coordinator;table.target=context.coordinator;table.doubleAction=#selector(Coordinator.activateRow(_:))
        table.allowsMultipleSelection=true;table.allowsEmptySelection=true;table.allowsColumnReordering=false;table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight=26;table.intercellSpacing=NSSize(width:8,height:1);table.backgroundColor = .clear;table.usesAlternatingRowBackgroundColors=false;table.style = .inset
        let name=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("name"));name.title="Name";name.minWidth=120;name.width=270
        name.sortDescriptorPrototype=NSSortDescriptor(key:"name",ascending:true,selector:#selector(NSString.localizedStandardCompare(_:)))
        let size=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("size"));size.title="Size";size.width=91;size.minWidth=65;size.maxWidth=115
        size.sortDescriptorPrototype=NSSortDescriptor(key:"size",ascending:true)
        table.addTableColumn(name);table.addTableColumn(size);table.sortDescriptors=[name.sortDescriptorPrototype!]
        table.dragRemote=remote
        table.setDraggingSourceOperationMask(.copy,forLocal:true);table.setDraggingSourceOperationMask(.copy,forLocal:false)
        table.registerForDraggedTypes([NSPasteboard.PasteboardType(PaneDrag.type.identifier),.fileURL]+NSFilePromiseReceiver.readableDraggedTypes.map{NSPasteboard.PasteboardType($0)})
        table.onKey={[weak c=context.coordinator,weak table] e in guard let table else{return false};return c?.handleKey(e,table:table) ?? false}
        table.contextMenuAt={[weak c=context.coordinator,weak table] row in guard let table else{return nil};return c?.menu(row:row,table:table)}
        scroll.documentView=table
        context.coordinator.apply(table,self)
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context){if let table=scroll.documentView as? Table{context.coordinator.apply(table,self)}}
    @MainActor final class Coordinator:NSObject,NSTableViewDataSource,NSTableViewDelegate {
        var parent:NativeFileTable
        var rows:[Entry]=[]
        var updating=false
        private var lastEntries:[Entry]=[]
        private var lastSort:[NSSortDescriptor]=[]
        init(_ parent:NativeFileTable){self.parent=parent}
        private func sorted(_ table:NSTableView)->[Entry]{
            let descriptor=table.sortDescriptors.first,ascending=descriptor?.ascending ?? true
            return parent.entries.sorted{a,b in
                if a.directory != b.directory{return a.directory}
                if descriptor?.key=="size" && a.size != b.size{return ascending ? a.size<b.size:a.size>b.size}
                let cmp=a.name.localizedStandardCompare(b.name)
                if cmp == .orderedSame{return a.path<b.path}
                return ascending ? cmp == .orderedAscending:cmp == .orderedDescending
            }
        }
        func apply(_ table:NSTableView,_ p:NativeFileTable){
            parent=p
            updating=true
            defer{updating=false}
            if lastEntries != p.entries || lastSort != table.sortDescriptors {
                let replacement=sorted(table)
                lastEntries=p.entries;lastSort=table.sortDescriptors
                if rows != replacement {rows=replacement;table.reloadData()}
            }
            let ids=IndexSet(rows.indices.filter{parent.selection.contains(rows[$0].id)})
            if ids != table.selectedRowIndexes{table.selectRowIndexes(ids,byExtendingSelection:false)}
        }
        func numberOfRows(in tableView:NSTableView)->Int{rows.count}
        func tableView(_ tableView:NSTableView,sortDescriptorsDidChange oldDescriptors:[NSSortDescriptor]){apply(tableView,parent)}
        func tableViewSelectionDidChange(_ notification:Notification){
            guard !updating,let table=notification.object as? NSTableView else{return}
            let ids=Set(table.selectedRowIndexes.compactMap{rows.indices.contains($0) ? rows[$0].id:nil})
            if ids != parent.selection{parent.selection=ids}
        }
        func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
            guard rows.indices.contains(row),let col=tableColumn else{return nil}
            let e=rows[row],name=col.identifier.rawValue=="name"
            let cell=NSTableCellView()
            let label=NSTextField(labelWithString:name ? e.name:(e.directory ? "—":pretty(e.size)))
            label.lineBreakMode = .byTruncatingTail;label.font = name ? .systemFont(ofSize:13):.monospacedDigitSystemFont(ofSize:12,weight:.regular)
            label.textColor = name ? .labelColor:.secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints=false
            cell.addSubview(label);cell.textField=label
            var leading=cell.leadingAnchor
            if name {
                let icon=NSImageView(image:NSImage(systemSymbolName:e.directory ? "folder.fill":"doc",accessibilityDescription:nil) ?? NSImage())
                icon.contentTintColor = .secondaryLabelColor;icon.translatesAutoresizingMaskIntoConstraints=false;cell.addSubview(icon)
                NSLayoutConstraint.activate([icon.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:3),icon.centerYAnchor.constraint(equalTo:cell.centerYAnchor),icon.widthAnchor.constraint(equalToConstant:17),icon.heightAnchor.constraint(equalToConstant:17)])
                leading=icon.trailingAnchor
            }
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo:leading,constant:name ? 7:2),label.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-3),label.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
            cell.setAccessibilityLabel(name ? e.name:(e.directory ? "Folder":pretty(e.size)))
            return cell
        }
        @objc func activateRow(_ table:NSTableView){
            let row=table.clickedRow >= 0 ? table.clickedRow:table.selectedRow
            guard rows.indices.contains(row) else{return}
            activate(rows[row])
        }
        private func activate(_ e:Entry){if e.directory{parent.open(e)}else{parent.preview(e)}}
        func handleKey(_ e:NSEvent,table:NSTableView)->Bool{
            let keys=table.selectedRowIndexes
            let selected=keys.compactMap{rows.indices.contains($0) ? rows[$0]:nil}
            if e.modifierFlags.contains(.command) {
                switch e.charactersIgnoringModifiers?.lowercased(){case "c":if !selected.isEmpty{parent.copy(Set(selected.map(\.id)));return true}
                case "v":if parent.canPaste{parent.paste();return true}
                case "o":if selected.count==1{activate(selected[0]);return true}
                default:break}
            }
            if e.keyCode==36 || e.keyCode==76,selected.count==1{activate(selected[0]);return true}
            if e.keyCode==49,selected.count==1,!selected[0].directory{parent.preview(selected[0]);return true}
            return false
        }
        private var actions:[()->Void]=[]
        @objc func performMenu(_ sender:NSMenuItem){if actions.indices.contains(sender.tag){actions[sender.tag]()}}
        func menu(row:Int,table:NSTableView)->NSMenu?{
            if rows.indices.contains(row),!table.selectedRowIndexes.contains(row){table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)}
            let picked=table.selectedRowIndexes.compactMap{rows.indices.contains($0) ? rows[$0]:nil}
            let ids=Set(picked.map(\.id));let menu=NSMenu();actions=[]
            func add(_ title:String,_ action:@escaping ()->Void){
                let item=NSMenuItem(title:title,action:#selector(performMenu(_:)),keyEquivalent:"");item.target=self;item.tag=actions.count;actions.append(action);menu.addItem(item)
            }
            if picked.count==1,let e=picked.first{
                add(e.directory ? "Open Folder":"Quick Look"){[p=parent] in if e.directory{p.open(e)}else{p.preview(e)}}
                add("Rename…"){[p=parent] in p.rename(e)};add("Get Info"){[p=parent] in p.inspect(e)}
                if let reveal=parent.reveal{add("Show in Finder"){reveal(e)}}
            }
            if !ids.isEmpty {add("Copy"){[p=parent] in p.copy(ids)};add("Copy to Other Pane"){[p=parent] in p.copyAcross(ids)};add("Remove…"){[p=parent] in p.remove(ids)}}
            if parent.canPaste {add("Paste"){[p=parent] in p.paste()}}
            menu.addItem(.separator());add("New Folder…"){[p=parent] in p.createFolder()}
            return menu
        }
        func tableView(_ tableView:NSTableView,pasteboardWriterForRow row:Int)->NSPasteboardWriting? {
            guard parent.allowDrag,rows.indices.contains(row) else{return nil}
            let result=parent.writer(rows[row])
            nativeDragLog.info("Table requested a drag writer; available=\(result != nil)")
            return result
        }
        func tableView(_ tableView:NSTableView,draggingSession session:NSDraggingSession,willBeginAt screenPoint:NSPoint,forRowIndexes rowIndexes:IndexSet){
            if let table=tableView as? Table {
                table.dragSnapshot=rowIndexes.compactMap{rows.indices.contains($0) ? parent.internalDrag(rows[$0]):nil}
            }
            session.animatesToStartingPositionsOnCancelOrFail=true
            nativeDragLog.info("Native dragging session began with \(rowIndexes.count) rows")
        }
        func tableView(_ tableView:NSTableView,draggingSession session:NSDraggingSession,endedAt screenPoint:NSPoint,operation:NSDragOperation){
            (tableView as? Table)?.dragSnapshot=[]
            nativeDragLog.info("Native dragging session ended; operation=\(operation.rawValue)")
        }
        func tableView(_ tableView:NSTableView,validateDrop info:NSDraggingInfo,proposedRow row:Int,proposedDropOperation dropOperation:NSTableView.DropOperation)->NSDragOperation{
            guard parent.allowDrop else{return []}
            if let source=info.draggingSource as? Table {
                guard source !== tableView,source.dragRemote != parent.remote,!source.dragSnapshot.isEmpty else{return []}
                tableView.setDropRow(-1,dropOperation:.on);return .copy
            }
            let pb=info.draggingPasteboard,privateType=NSPasteboard.PasteboardType(PaneDrag.type.identifier)
            if let data=pb.data(forType:privateType),let packet=try? JSONDecoder().decode(PaneDrag.self,from:data){
                guard packet.remote != parent.remote else{return []}
            }else if !parent.remote || pb.availableType(from:[.fileURL])==nil{return []}
            tableView.setDropRow(-1,dropOperation:.on)
            return .copy
        }
        func tableView(_ tableView:NSTableView,acceptDrop info:NSDraggingInfo,row:Int,dropOperation:NSTableView.DropOperation)->Bool {
            if let source=info.draggingSource as? Table {
                guard source !== tableView,source.dragRemote != parent.remote,!source.dragSnapshot.isEmpty else{return false}
                return parent.drop(source.dragSnapshot)
            }
            let privateType=NSPasteboard.PasteboardType(PaneDrag.type.identifier)
            var providers:[NSItemProvider]=[]
            for item in info.draggingPasteboard.pasteboardItems ?? [] {
                if let data=item.data(forType:privateType),let packet=try? JSONDecoder().decode(PaneDrag.self,from:data){providers.append(packet.provider())}
                else if parent.remote,let raw=item.string(forType:.fileURL),let url=URL(string:raw),url.isFileURL{providers.append(NSItemProvider(object:url as NSURL))}
            }
            return !providers.isEmpty && parent.drop(providers)
        }
    }
}
