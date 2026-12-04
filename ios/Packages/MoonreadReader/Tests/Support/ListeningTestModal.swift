import UIKit

@testable import MoonreadReader

@MainActor final class ListeningTestModal: UIViewController {
    var modal: UIViewController?
    var mounting = false
    override var isBeingPresented: Bool { mounting }
    override var isBeingDismissed: Bool { true }
    override var presentedViewController: UIViewController? { modal }
}
