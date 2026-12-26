import Foundation
import Darwin

public enum PrivateFiles {
    public static func outside(_ url:URL, root:URL) -> Bool {
        let base=root.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let path=url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return path != base && !path.hasPrefix(base+"/")
    }
    public static func write(_ data:Data,to destination:URL) throws {
        let temp=destination.deletingLastPathComponent().appendingPathComponent(".pt-"+UUID().uuidString)
        let fd=Darwin.open(temp.path,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd >= 0 else {throw PlainError("Cannot create a private library file.")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? handle.close();try? FileManager.default.removeItem(at:temp)}
        try handle.write(contentsOf:data);try handle.synchronize();try handle.close()
        guard Darwin.rename(temp.path,destination.path)==0 else {throw PlainError("Cannot replace library file.")}
    }
}
public enum RecoveryKeyExport {
    /// Called only by an explicit save action. The temporary file is private from creation.
    public static func write(_ text: String, to destination: URL, libraryRoot: URL) throws {
        guard PrivateFiles.outside(destination,root:libraryRoot) else {throw PlainError("Save the recovery key outside the library.")}
        try PrivateFiles.write(Data(text.utf8),to:destination)
    }
}
