import Foundation
import MoonreadCoreBindings

public extension BackupCancellation {
    func check() throws { if isCancelled() { throw CancellationError() } }
}
