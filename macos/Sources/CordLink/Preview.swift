import SwiftUI
import AppKit
import QuickLookUI
struct NativeQuickLook:NSViewRepresentable {
    let url:URL
    func makeNSView(context:Context)->QLPreviewView {
        let view=QLPreviewView(frame:.zero,style:.normal)!
        view.autostarts=true
        view.previewItem=url as NSURL
        return view
    }
    func updateNSView(_ view:QLPreviewView,context:Context){
        if (view.previewItem as? NSURL) != (url as NSURL) {view.previewItem=url as NSURL}
    }
}
struct PreviewSheet:View {
    let url:URL
    let close:()->Void
    var body:some View {
        VStack(spacing:0){
            HStack{Text(url.lastPathComponent).font(.headline).lineLimit(1);Spacer();Button("Done",action:close)}
                .padding(15)
            NativeQuickLook(url:url)
        }.frame(minWidth:660,minHeight:460)
    }
}
