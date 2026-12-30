import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OSLog

private let dragLog=Logger(subsystem:"com.cordlink.desktop",category:"FinderDrag")

/// Keep the delegate for the entire application lifetime. Finder may call
/// the delegate after the source table's drag session has already ended.
final class FinderPromisePayload:NSObject,@unchecked Sendable {
    let entry:Entry
    let fulfill:@MainActor (URL,@escaping (Error?)->Void)->Void
    init(entry:Entry,fulfill:@escaping @MainActor (URL,@escaping (Error?)->Void)->Void){self.entry=entry;self.fulfill=fulfill}
}
/// Row drags additionally advertise the app-private metadata representation
/// so older SwiftUI/AppKit pane drop targets do not need to materialize bytes.
final class InternalRowPromise:NSFilePromiseProvider {
    private var packet=Data()
    init(fileType:String,delegate:NSFilePromiseProviderDelegate,packet:Data){
        super.init();self.packet=packet;self.fileType=fileType;self.delegate=delegate
    }
    override func writableTypes(for pasteboard:NSPasteboard)->[NSPasteboard.PasteboardType]{
        super.writableTypes(for:pasteboard)+[NSPasteboard.PasteboardType(PaneDrag.type.identifier)]
    }
    override func pasteboardPropertyList(forType type:NSPasteboard.PasteboardType)->Any?{
        if type.rawValue==PaneDrag.type.identifier{return packet};return super.pasteboardPropertyList(forType:type)
    }
    override func writingOptions(forType type:NSPasteboard.PasteboardType,pasteboard:NSPasteboard)->NSPasteboard.WritingOptions{
        if type.rawValue==PaneDrag.type.identifier{return []};return super.writingOptions(forType:type,pasteboard:pasteboard)
    }
}
final class FinderPromiseDelegate:NSObject,NSFilePromiseProviderDelegate,@unchecked Sendable {
    static let shared=FinderPromiseDelegate()
    private let promiseQueue:OperationQueue={
        let q=OperationQueue();q.name="Cord Link file promises";q.maxConcurrentOperationCount=1;return q
    }()
    @MainActor func makePromise(entry:Entry,internalPacket:Data?=nil,fulfill:@escaping @MainActor (URL,@escaping (Error?)->Void)->Void)->NSFilePromiseProvider{
        let candidate=entry.directory ? UTType.folder:(UTType(filenameExtension:(entry.name as NSString).pathExtension) ?? .data)
        let type=(candidate.conforms(to:.data) || candidate.conforms(to:.directory)) ? candidate:UTType.data
        // Use Apple's unmodified provider and the designated promise initializer.
        let provider:NSFilePromiseProvider = internalPacket.map{InternalRowPromise(fileType:type.identifier,delegate:self,packet:$0)} ?? NSFilePromiseProvider(fileType:type.identifier,delegate:self)
        provider.userInfo=FinderPromisePayload(entry:entry,fulfill:fulfill)
        dragLog.info("Created native Finder promise")
        return provider
    }
    @MainActor func filePromiseProvider(_ filePromiseProvider:NSFilePromiseProvider,fileNameForType fileType:String)->String{
        (filePromiseProvider.userInfo as? FinderPromisePayload)?.entry.name ?? "Cord Link item"
    }
    func filePromiseProvider(_ filePromiseProvider:NSFilePromiseProvider,writePromiseTo url:URL,completionHandler:@escaping (Error?)->Void){
        guard let payload=filePromiseProvider.userInfo as? FinderPromisePayload else{completionHandler(CordError(message:"File promise expired. Drag the item again."));return}
        dragLog.info("Finder accepted drop; scheduling transfer")
        DispatchQueue.main.async {
            payload.fulfill(url){error in
                if error == nil{dragLog.info("Finder promise completed")}
                else{dragLog.error("Finder promise failed")}
                completionHandler(error)
            }
        }
    }
    @MainActor func operationQueue(for filePromiseProvider:NSFilePromiseProvider)->OperationQueue {promiseQueue}
}

/// Explicit native drag source for exporting selected items. This is separate
/// from SwiftUI gestures and the NSTableView's internal copy destinations.
struct FinderDragHandle:NSViewRepresentable{
    let enabled:Bool
    let providers:()->[NSPasteboardWriting]
    func makeNSView(context:Context)->Handle{let h=Handle();h.setAccessibilityRole(.button);h.setAccessibilityLabel("Drag selected Android items to Finder");return h}
    func updateNSView(_ view:Handle,context:Context){view.enabled=enabled;view.providers=providers;view.needsDisplay=true}
    final class Handle:NSView,NSDraggingSource{
        var enabled=false
        var providers:(()->[NSPasteboardWriting])?
        private var origin:NSPoint?
        private var started=false
        override var acceptsFirstResponder:Bool{true}
        override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
        override func resetCursorRects(){if enabled{addCursorRect(bounds,cursor:.openHand)}}
        override func draw(_ dirtyRect:NSRect){
            let rect=bounds.insetBy(dx:0.5,dy:0.5)
            NSColor.controlBackgroundColor.withAlphaComponent(enabled ? 0.65:0.25).setFill()
            let path=NSBezierPath(roundedRect:rect,xRadius:12,yRadius:12);path.fill()
            NSColor.separatorColor.withAlphaComponent(0.5).setStroke();path.stroke()
            let title="⇧  Drag selected to Finder"
            let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:12,weight:.medium),.foregroundColor:enabled ? NSColor.labelColor:NSColor.tertiaryLabelColor]
            let size=(title as NSString).size(withAttributes:attrs)
            (title as NSString).draw(at:NSPoint(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2),withAttributes:attrs)
        }
        override func mouseDown(with event:NSEvent){if enabled{origin=event.locationInWindow;started=false}}
        override func mouseUp(with event:NSEvent){origin=nil;started=false}
        override func mouseDragged(with event:NSEvent){
            guard enabled,!started,let origin,hypot(event.locationInWindow.x-origin.x,event.locationInWindow.y-origin.y)>4 else{return}
            let items=(providers?() ?? []).map(NSDraggingItem.init(pasteboardWriter:))
            guard !items.isEmpty else{return}
            started=true;dragLog.info("Explicit Finder drag source started with \(items.count) items")
            let point=convert(event.locationInWindow,from:nil)
            let icon=NSImage(systemSymbolName:"doc.on.doc.fill",accessibilityDescription:"Export") ?? NSImage()
            for (i,item) in items.enumerated(){item.setDraggingFrame(NSRect(x:point.x-20+CGFloat(i*3),y:point.y-20+CGFloat(i*3),width:40,height:40),contents:icon)}
            let session=beginDraggingSession(with:items,event:event,source:self)
            session.animatesToStartingPositionsOnCancelOrFail=true
        }
        func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation{.copy}
        func draggingSession(_ session:NSDraggingSession,endedAt screenPoint:NSPoint,operation:NSDragOperation){dragLog.info("Explicit Finder drag ended; operation=\(operation.rawValue)");origin=nil;started=false}
    }
}
