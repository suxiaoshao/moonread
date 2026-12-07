#if DEBUG
    import OSLog
    import SwiftUI
    import UIKit

    /// Opt-in while the ordinary compact pages are being evaluated in isolation.
    struct ReaderCompactSheetPrototype: UIViewControllerRepresentable {
        let configuration: Configuration?
        let visibilityChanged: (Bool) -> Void
        let dismissed: (ReaderHostToken, Bool) -> Void

        struct Configuration {
            let token: ReaderHostToken
            let scope: ReaderNativeToolScope
            let content: AnyView
            let footer: AnyView
            let footerHeight: CGFloat
            let background: UIColor
            let scheme: UIUserInterfaceStyle
            let inputEnabled: Bool
            let confirmed: (ReaderHostToken) -> Void
        }

        func makeUIViewController(context: Context) -> Anchor { Anchor() }

        func updateUIViewController(_ controller: Anchor, context: Context) {
            controller.bridge = self
            Task { @MainActor [weak controller] in controller?.synchronize() }
        }

        static func dismantleUIViewController(_ controller: Anchor, coordinator: ()) {
            controller.bridge = nil
            controller.synchronize()
        }

        final class Anchor: UIViewController {
            var bridge: ReaderCompactSheetPrototype?
            private var panel: Panel?

            override func loadView() {
                view = UIView()
                view.isUserInteractionEnabled = false
            }

            override func viewDidAppear(_ animated: Bool) {
                super.viewDidAppear(animated)
                synchronize()
            }

            func synchronize() {
                if let panel {
                    if let configuration = bridge?.configuration, configuration.token.id == panel.token.id, !panel.isBeingDismissed {
                        panel.update(configuration)
                    } else if !panel.isBeingDismissed {
                        panel.freezeInput()
                        panel.dismiss(animated: true) { [weak self, weak panel] in
                            guard let panel else { return }
                            self?.release(panel, interactive: false)
                        }
                    }
                    return
                }
                guard let bridge, let configuration = bridge.configuration, let window = viewIfLoaded?.window,
                    let presenter = navigationController ?? parent, presenter.presentedViewController == nil
                else { return }
                let panel = Panel(configuration, initialWidth: window.bounds.width)
                self.panel = panel
                panel.interactivelyDismissed = { [weak self, weak panel] in
                    guard let panel else { return }
                    self?.release(panel, interactive: true)
                }
                bridge.visibilityChanged(true)
                configuration.scope.attach(panel)
                presenter.present(panel, animated: true)
            }

            private func release(_ panel: Panel, interactive: Bool) {
                guard self.panel === panel else { return }
                self.panel = nil
                bridge?.dismissed(panel.token, interactive)
                bridge?.visibilityChanged(false)
            }
        }

        private final class Panel: UIViewController, UISheetPresentationControllerDelegate {
            private static let compactID = UISheetPresentationController.Detent.Identifier("readerCompactPrototype")
            private static let traceGeometry = ProcessInfo.processInfo.arguments.contains("--reader-compact-sheet-trace")
            private static let logger = Logger(subsystem: "dev.moonread.Moonread", category: "compactPrototype")
            private let viewport = UIScrollView()
            private let contentHost: UIHostingController<AnyView>
            private let footerHost: UIHostingController<AnyView>
            private let initialWidth: CGFloat
            private var configuration: Configuration
            private var contentHeight: NSLayoutConstraint?
            private var footerHeight: NSLayoutConstraint?
            private var detentHeight: CGFloat = 0
            private var appeared = false
            private var freezingInput = false
            var interactivelyDismissed: (() -> Void)?
            var token: ReaderHostToken { configuration.token }

            init(_ configuration: Configuration, initialWidth: CGFloat) {
                self.configuration = configuration
                self.initialWidth = initialWidth
                contentHost = UIHostingController(rootView: configuration.content)
                footerHost = UIHostingController(rootView: configuration.footer)
                super.init(nibName: nil, bundle: nil)
                modalPresentationStyle = .formSheet
                loadViewIfNeeded()
                measure(at: initialWidth)
                if let sheet = sheetPresentationController {
                    sheet.detents = [
                        .custom(identifier: Self.compactID) { [weak self] context in
                            guard let self else { return nil }
                            return min(detentHeight, context.maximumDetentValue)
                        }
                    ]
                    sheet.selectedDetentIdentifier = Self.compactID
                    sheet.largestUndimmedDetentIdentifier = Self.compactID
                    sheet.prefersGrabberVisible = true
                    sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                    sheet.preferredCornerRadius = 32
                    sheet.delegate = self
                }
            }

            required init?(coder: NSCoder) { nil }

            override func viewDidLoad() {
                super.viewDidLoad()
                view.accessibilityIdentifier = "readerCompactSheetPrototype"
                viewport.contentInsetAdjustmentBehavior = .never
                viewport.showsVerticalScrollIndicator = false
                viewport.clipsToBounds = true
                viewport.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(viewport)

                let content = embed(contentHost, in: viewport)
                let footer = embed(footerHost, in: view)
                let contentHeight = content.heightAnchor.constraint(equalToConstant: 0)
                let footerHeight = footer.heightAnchor.constraint(equalToConstant: configuration.footerHeight)
                self.contentHeight = contentHeight
                self.footerHeight = footerHeight
                NSLayoutConstraint.activate([
                    footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                    footerHeight,
                    viewport.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                    viewport.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    viewport.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    viewport.bottomAnchor.constraint(equalTo: footer.topAnchor),
                    content.leadingAnchor.constraint(equalTo: viewport.contentLayoutGuide.leadingAnchor),
                    content.trailingAnchor.constraint(equalTo: viewport.contentLayoutGuide.trailingAnchor),
                    content.topAnchor.constraint(equalTo: viewport.contentLayoutGuide.topAnchor),
                    content.bottomAnchor.constraint(equalTo: viewport.contentLayoutGuide.bottomAnchor),
                    content.widthAnchor.constraint(equalTo: viewport.frameLayoutGuide.widthAnchor),
                    contentHeight,
                ])
                applyAppearance()
                applyInput()
            }

            private func embed(_ host: UIHostingController<AnyView>, in container: UIView) -> UIView {
                addChild(host)
                host.safeAreaRegions = []
                host.view.backgroundColor = .clear
                host.view.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(host.view)
                host.didMove(toParent: self)
                return host.view
            }

            override func viewWillLayoutSubviews() {
                super.viewWillLayoutSubviews()
                // UIKit supplies the actual floating or edge-attached width during its first layout.
                guard !freezingInput, view.bounds.width > 0, measuredWidth != view.bounds.width else { return }
                resize(at: view.bounds.width)
            }

            override func viewDidLayoutSubviews() {
                super.viewDidLayoutSubviews()
                guard Self.traceGeometry, let window = view.window else { return }
                let root = view.convert(view.bounds, to: window)
                let footer = footerHost.view.frame
                Self.logger.notice(
                    "layout root=\(root.minX) \(root.minY) \(root.width) \(root.height) safe=\(self.view.safeAreaInsets.bottom) windowSafe=\(window.safeAreaInsets.bottom) footer=\(footer.minY) \(footer.height) bounds=\(self.view.bounds.height) detent=\(self.detentHeight)"
                )
            }

            override func viewDidAppear(_ animated: Bool) {
                super.viewDidAppear(animated)
                guard !appeared else { return }
                appeared = true
                configuration.confirmed(token)
            }

            override func viewWillDisappear(_ animated: Bool) {
                super.viewWillDisappear(animated)
                guard let transitionCoordinator, transitionCoordinator.isInteractive else { return }
                freezeInput()
                transitionCoordinator.notifyWhenInteractionChanges { [weak self] context in
                    guard let self, context.isCancelled else { return }
                    freezingInput = false
                    applyInput()
                }
            }

            func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
                configuration.inputEnabled && !freezingInput
            }

            func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
                interactivelyDismissed?()
            }

            func freezeInput() {
                freezingInput = true
                applyInput()
            }

            func update(_ next: Configuration) {
                guard !freezingInput else { return }
                configuration = next
                applyAppearance()
                applyInput()
                footerHost.rootView = next.footer
                resize(at: measuredWidth ?? initialWidth, content: next.content)
            }

            private func applyAppearance() {
                overrideUserInterfaceStyle = configuration.scheme
                view.backgroundColor = configuration.background
            }

            private func applyInput() {
                let enabled = configuration.inputEnabled && !freezingInput
                view.isUserInteractionEnabled = enabled
                view.accessibilityElementsHidden = !enabled
            }

            private var measuredWidth: CGFloat?

            private func resize(at width: CGFloat, content: AnyView? = nil) {
                let changes = {
                    if let content { self.contentHost.rootView = content }
                    let previous = self.detentHeight
                    self.measure(at: width)
                    if self.detentHeight != previous { self.sheetPresentationController?.invalidateDetents() }
                }
                if appeared, let sheet = sheetPresentationController {
                    sheet.animateChanges(changes)
                } else {
                    changes()
                }
            }

            private func measure(at width: CGFloat) {
                measuredWidth = width
                let top = ceil(contentHost.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                contentHeight?.constant = top
                footerHeight?.constant = configuration.footerHeight
                detentHeight = max(60, top + configuration.footerHeight)
            }
        }
    }
#endif
