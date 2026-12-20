import UIKit

enum ReaderKeyboardTool {
    case directory, search, back
}

extension ReadingController {
    static func makeReaderKeyCommands() -> [UIKeyCommand] {
        let action = #selector(handleReaderKeyCommand(_:))
        let previous = UIKeyCommand(title: pageActionNames[0], action: action, input: UIKeyCommand.inputLeftArrow, modifierFlags: .command)
        let next = UIKeyCommand(title: pageActionNames[1], action: action, input: UIKeyCommand.inputRightArrow, modifierFlags: .command)
        // Give the reading command priority only while the body owns keyboard
        // navigation. Editing and text selection keep the native commands.
        previous.wantsPriorityOverSystemBehavior = true
        next.wantsPriorityOverSystemBehavior = true
        return [
            previous, next,
            UIKeyCommand(title: String(localized: "目录"), action: action, input: "d", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: String(localized: "搜索"), action: action, input: "f", modifierFlags: .command),
            UIKeyCommand(title: String(localized: "返回"), action: action, input: "[", modifierFlags: .command),
        ]
    }

    var canUseReaderKeyCommands: Bool {
        keyboardNavigationEnabled && !isInteracting && !rebuilding && !needsRebuild
            && selectionStart == nil && pendingNavigation == nil
    }

    func updateKeyboardNavigation(_ enabled: Bool) {
        guard keyboardNavigationEnabled != enabled else { return }
        keyboardNavigationEnabled = enabled
        if enabled {
            DispatchQueue.main.async { [weak self] in self?.claimReaderKeyboardFocus() }
        } else if isFirstResponder {
            resignFirstResponder()
        }
    }

    func claimReaderKeyboardFocus() {
        guard canUseReaderKeyCommands, !isFirstResponder, let window = viewIfLoaded?.window, window.isKeyWindow,
            !hasActiveTextInput(in: window)
        else { return }
        becomeFirstResponder()
    }

    private func hasActiveTextInput(in view: UIView) -> Bool {
        (view !== activeTextView && view.isFirstResponder && view is any UITextInput)
            || view.subviews.contains(where: hasActiveTextInput)
    }

    @objc func handleReaderKeyCommand(_ command: UIKeyCommand) {
        guard canUseReaderKeyCommands, let window = viewIfLoaded?.window, !hasActiveTextInput(in: window) else { return }
        switch command.input {
        case UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow:
            let forward = command.input == UIKeyCommand.inputRightArrow
            if settings?.mode == .pages {
                movePage(forward ? 1 : -1)
            } else if scrollReadingPage(forward: forward) {
                refocusAccessibleBody()
            }
        case "d": openKeyboardTool(.directory)
        case "f": openKeyboardTool(.search)
        case "[": openKeyboardTool(.back)
        default: break
        }
    }
}
