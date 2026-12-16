import Darwin
import Foundation

/// Calls `onChange` when a file in `directory` is written or replaced.
@MainActor
final class DirectoryWatch {
    private var source: DispatchSourceFileSystemObject?

    func start(directory: URL, onChange: @escaping @MainActor () -> Void) {
        stop()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
    }
}
