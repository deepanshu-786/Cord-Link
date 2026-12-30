import Foundation
import FileProvider

// Both ends are established through Apple's restricted File Provider service.
// No network listener, shared credentials, or device access in the extension.
let cordMountServiceName = NSFileProviderServiceName("com.cordlink.desktop.mount.bridge.v1")
@objc protocol CordMountServiceProtocol {
    func connectHost(reply: @escaping (NSError?) -> Void)
}
@objc protocol CordMountHostProtocol {
    func list(_ path: String, reply: @escaping (Data?, NSError?) -> Void)
    func lookup(_ path:String, reply:@escaping(Data?,NSError?)->Void)
    func beginFetch(_ path: String, reply: @escaping (String?, NSNumber?, NSError?) -> Void)
    func readChunk(_ token: String, offset: NSNumber, length: NSNumber, reply: @escaping (Data?, NSError?) -> Void)
    func endFetch(_ token: String, reply: @escaping (NSError?) -> Void)
}
struct MountedEntry: Codable, Hashable, Sendable {
    let name:String
    let path:String
    let parent:String
    let directory:Bool
    let size:Int64
}
extension NSFileProviderItemIdentifier {
    static func cordIdentifier(_ path:String)->Self {
        if path == "/" {return .rootContainer}
        return Self("path:"+Data(path.utf8).base64EncodedString())
    }
    var cordPath:String? {
        if self == .rootContainer {return "/"}
        guard rawValue.hasPrefix("path:"),let data=Data(base64Encoded:String(rawValue.dropFirst(5))) else {return nil}
        return String(data:data,encoding:.utf8)
    }
}
