import AppKit

final class SingleKeyRelay: NSObject, PageScriptReceiving {
    static let name = "yabSingleKey"
    static let shared = SingleKeyRelay()
    static var enabled: Bool { Store.settings.bool(forKey: "keys.singleNavigation") }

    enum Action: Equatable {
        case command(Command), ask, summarize, move(Int), home
        case closePartner, copyPartner, summarizePartner, homePartner
    }

    private static let actions: [String: Action] = [
        "j": .command(.nextTab), "ArrowDown": .command(.nextTab),
        "k": .command(.previousTab), "ArrowUp": .command(.previousTab),
        "d": .command(.closeTab), "v": .command(.splitView),
        " ": .command(.newTab), "/": .command(.newTab),
        "[": .command(.back), "]": .command(.forward), "z": .command(.undoBrowserAction),
        "l": .command(.copyAddress), "o": .command(.floatVideo), "a": .ask, "s": .summarize,
        "w": .command(.newSpace), "m": .command(.moveToSpace), "alt+w": .command(.renameSpace),
        "alt+j": .move(1), "alt+k": .move(-1),
        "shift+d": .closePartner, "shift+l": .copyPartner, "shift+s": .summarizePartner,
        "ctrl+r": .home, "ctrl+shift+r": .homePartner,
    ]

    static func action(for key: String, split: Bool) -> Action? {
        guard let action = actions[key] else { return nil }
        switch action {
        case .command(.splitView): return split ? .command(.separate) : action
        case .closePartner, .copyPartner, .summarizePartner, .homePartner: return split ? action : nil
        default: return action
        }
    }

    func receive(_ message: PageScriptMessage) {
        guard message.frame.isMain, let key = message.body as? String else { return }
        MainActor.assumeIsolated {
            guard Self.enabled, let page = message.sourceView, let window = page.window,
                  window.isKeyWindow, window.firstResponder === page, window.attachedSheet == nil,
                  NSApp.modalWindow == nil, !Keymap.shared.recording,
                  let browser = BrowserWindows.shared.browser(for: window),
                  !browser.fieldShowing, !browser.finding, !browser.switcher.open, browser.peeking == nil,
                  let tab = browser.active, tab.builtPage === page, !tab.typing, !tab.immersed,
                  !MailPage.isMail(tab.address) else { return }
            let partner = browser.partner(of: tab)
            guard let action = Self.action(for: key, split: partner != nil) else { return }
            switch action {
            case .command(let command): command.run(in: browser)
            case .ask: browser.askInChat(about: tab)
            case .summarize, .summarizePartner:
                guard let target = action == .summarize ? tab : partner, !target.shy else { return }
                browser.askInChat(about: target, words: ChatIdeas.plain[0])
            case .move(let by): browser.nudge(by)
            case .home, .homePartner:
                guard let target = action == .home ? tab : partner, target.awayFromHome else { return }
                browser.goHome(target)
            case .closePartner:
                if let partner { browser.shut(partner) }
            case .copyPartner:
                if let partner { browser.copyAddress(partner) }
            }
        }
    }

    /// Wait for later window listeners to claim the key. Space and the arrows have to stop scrolling now.
    static let script = """
    // Find can close on another page while this one is in the back-forward cache.
    window.addEventListener('pagehide', e => { if (e.persisted && e.isTrusted) window.__yabFinding = false; });
    window.addEventListener('keydown', e => {
      if (!e.isTrusted || e.isComposing || e.defaultPrevented || e.metaKey ||
          e.getModifierState('CapsLock')) return;
      const modifiers = (e.ctrlKey ? 'ctrl+' : '') + (e.altKey ? 'alt+' : '') + (e.shiftKey ? 'shift+' : '');
      // Option can type a symbol instead of the letter on the key.
      const letter = e.altKey && e.code.startsWith('Key') ? e.code.slice(3) : e.key;
      const key = modifiers ? modifiers + letter.toLowerCase() : e.key;
      if (!\(actions.keys.sorted()).includes(key)) return;
      const background = node => node === document.body || node === document.documentElement;
      function browsing() {
        const body = document.body, root = document.documentElement;
        return !window.__yabFinding && body && background(document.activeElement) && document.designMode !== 'on' &&
          !body.isContentEditable && !root.matches(':focus-within') &&
          !body.hasAttribute('aria-activedescendant') && body.getAttribute('role') !== 'textbox' &&
          !document.pointerLockElement && !document.fullscreenElement;
      }
      if (!background(e.composedPath()[0]) || !browsing()) return;
      const send = () => window.webkit.messageHandlers.\(name).postMessage(key);
      if (key === ' ' || key === 'ArrowUp' || key === 'ArrowDown') {
        e.preventDefault();
        if (!e.repeat) send();
      } else if (!e.repeat) {
        setTimeout(() => { if (!e.defaultPrevented && browsing()) send(); }, 0);
      }
    });
    """
}
