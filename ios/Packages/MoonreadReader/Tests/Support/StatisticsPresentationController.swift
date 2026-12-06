import UIKit

@MainActor final class StatisticsPresentationController: UIViewController {
    var modal: UIViewController?
    var dismissing = false
    override var presentedViewController: UIViewController? { modal }
    override var isBeingDismissed: Bool { dismissing }
}
