import Foundation
struct FolderHistory: Equatable {
    private(set) var back:[String]=[]
    private(set) var forward:[String]=[]
    mutating func visit(from:String,to:String) {
        guard from != to else{return}
        back.append(from);forward.removeAll()
    }
    mutating func goBack(from:String)->String? {
        guard let next=back.popLast() else{return nil}
        forward.append(from);return next
    }
    mutating func goForward(from:String)->String? {
        guard let next=forward.popLast() else{return nil}
        back.append(from);return next
    }
}
