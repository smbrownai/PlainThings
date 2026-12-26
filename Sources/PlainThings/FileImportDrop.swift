import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum FileDropURLs {
    static func containsFiles(_ pasteboard:NSPasteboard)->Bool { pasteboard.types?.contains(.fileURL) == true }
    static func read(_ pasteboard:NSPasteboard)->[URL] { (pasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]) ?? [] }
    static func load(_ provider:NSItemProvider)async->URL? {
        await withCheckedContinuation{continuation in
            provider.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil){item,_ in
                let url:URL?
                if let value=item as? URL{url=value}
                else if let data=item as? Data{url=URL(dataRepresentation:data,relativeTo:nil)}
                else if let string=item as? String{url=URL(string:string)}
                else{url=nil}
                continuation.resume(returning:url?.isFileURL == true ? url : nil)
            }
        }
    }
}
@MainActor struct WorkspaceFileDrop:DropDelegate {
    let model:AppModel
    @Binding var targeted:Bool
    @Binding var token:UUID?
    func validateDrop(info:DropInfo)->Bool {model.fileImportToken != nil && info.hasItemsConforming(to:[UTType.fileURL])}
    func dropEntered(info:DropInfo){token=model.fileImportToken;targeted=token != nil}
    func dropExited(info:DropInfo){targeted=false;token=nil}
    func dropUpdated(info:DropInfo)->DropProposal?{DropProposal(operation:token != nil && token==model.fileImportToken ? .copy : .forbidden)}
    func performDrop(info:DropInfo)->Bool {
        defer{targeted=false;token=nil}
        guard let token,token==model.fileImportToken else{return false}
        return model.importDropProviders(info.itemProviders(for:[UTType.fileURL]),token:token)
    }
}
