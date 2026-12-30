#if DEBUG
import AppKit
import SwiftUI
import OSLog
private let qaLog=Logger(subsystem:"com.cordlink.desktop",category:"FinderDrag")
/// Debug-only receiver for a real mouse drag against isolated fixture data.
struct QAPromiseReceiver:NSViewRepresentable{
    let destination:URL
    func makeNSView(context:Context)->Receiver{
        let v=Receiver();v.destination=destination
        v.registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map{NSPasteboard.PasteboardType($0)})
        return v
    }
    func updateNSView(_ nsView:Receiver,context:Context){nsView.destination=destination;nsView.needsDisplay=true}
    final class Receiver:NSView {
        var destination=URL(fileURLWithPath:"/tmp")
        private var state="QA: Drop an Android test file here"
        private let q=OperationQueue()
        override func draw(_ dirtyRect:NSRect){
            NSColor.systemGreen.withAlphaComponent(0.2).setFill();bounds.fill()
            let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:13,weight:.medium),.foregroundColor:NSColor.labelColor]
            (state as NSString).draw(at:NSPoint(x:12,y:12),withAttributes:attrs)
        }
        override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation{
            qaLog.info("QA destination entered")
            let types=NSFilePromiseReceiver.readableDraggedTypes.map{NSPasteboard.PasteboardType($0)}
            return sender.draggingPasteboard.availableType(from:types) != nil ? .copy:[]
        }
        override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation{draggingEntered(sender)}
        override func performDragOperation(_ sender:NSDraggingInfo)->Bool{
            qaLog.info("QA destination performed drop")
            guard let receivers=sender.draggingPasteboard.readObjects(forClasses:[NSFilePromiseReceiver.self],options:nil) as? [NSFilePromiseReceiver],!receivers.isEmpty else{return false}
            state="QA: Receiver accepted \(receivers.count) promise(s)";needsDisplay=true
            for receiver in receivers {
                receiver.receivePromisedFiles(atDestination:destination,options:[:],operationQueue:q){url,error in
                    DispatchQueue.main.async{self.state=error==nil ? "QA: Received "+url.lastPathComponent:"QA: Failed: "+(error?.localizedDescription ?? "Unknown");self.needsDisplay=true}
                }
            }
            return true
        }
    }
}
#endif
