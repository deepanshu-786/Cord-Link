import Foundation
import FileProvider

func mountError(_ code:NSFileProviderError.Code)->NSError {NSError(domain:NSFileProviderErrorDomain,code:code.rawValue)}
final class MountBridge: NSObject, NSFileProviderServiceSource, NSXPCListenerDelegate, CordMountServiceProtocol {
    let serviceName=cordMountServiceName
    var isRestricted:Bool { true }
    private let lock=NSLock()
    private var listeners:[NSXPCListener]=[]
    private var connections:[NSXPCConnection]=[]
    private var current:NSXPCConnection?
    func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
        let listener=NSXPCListener.anonymous()
        listener.delegate=self
        lock.withLock{listeners.append(listener)}
        listener.resume()
        return listener.endpoint
    }
    func listener(_ listener:NSXPCListener,shouldAcceptNewConnection newConnection:NSXPCConnection)->Bool {
        newConnection.exportedInterface=NSXPCInterface(with:CordMountServiceProtocol.self)
        newConnection.exportedObject=self
        newConnection.remoteObjectInterface=NSXPCInterface(with:CordMountHostProtocol.self)
        newConnection.invalidationHandler={[weak self,weak newConnection] in
            guard let self,let newConnection else{return}
            self.lock.withLock{
                self.connections.removeAll{$0 === newConnection}
                if self.current === newConnection{self.current=nil}
            }
        }
        lock.withLock{connections.append(newConnection);current=newConnection}
        newConnection.resume()
        return true
    }
    func connectHost(reply:@escaping(NSError?)->Void){reply(nil)}
    func host(errorHandler:@escaping(Error)->Void)->CordMountHostProtocol? {
        let connection=lock.withLock{current}
        return connection?.remoteObjectProxyWithErrorHandler(errorHandler) as? CordMountHostProtocol
    }
    func invalidate(){
        let state=lock.withLock{let copy=(connections,listeners);connections=[];listeners=[];current=nil;return copy}
        state.0.forEach{$0.invalidate()}
        state.1.forEach{$0.invalidate()}
    }
}
