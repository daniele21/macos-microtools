# WhatsPulse (experimental)

Native AppKit menu bar wrapper around the official https://web.whatsapp.com/ using WKWebView. No Electron, Node, unofficial protocol, message content extraction, analytics or third-party backend. macOS 13+ and Command Line Tools.

## Install

```sh
make test-whatspulse
make refresh-whatspulse
```

Open the speech bubble icon in the menu bar. On first open, use WhatsApp on your phone → Linked devices → Link a device and scan the QR code. Select a chat and type/send a reply in the official web interface. Click the icon or outside the panel to close it (unless pinned). The same WebView is retained while the app runs; its persistent WebKit store is intended to keep the linked session across restarts.

## Controls

- Fixed 56-point menu bar item with unread title indicator: `–` = unknown, `0` = no reported unread activity, up to `99+`. The indicator is WhatsApp's own title count, not a guaranteed number of individual messages.
- Reply arrow / Cmd+Shift+R focuses the currently selected chat composer, when the expected DOM element is present. If not, click the composer manually. Never selects a recipient, inserts text or sends automatically.
- The compact native header contains Reply, Reload (Cmd+R), Open in browser, Pin and Settings. Pin keeps the panel open across outside clicks; click the menu-bar icon again or unpin to restore normal dismissal.
- Settings → Panel size: Compact (610 × 550 pt, 85% web zoom), Standard (840 × 640 pt, 100%) or Large (1080 × 780 pt, 100%). Sizes are capped to available screen space; the choice persists. Existing compact preferences are preserved.
- Settings → Unread activity notifications enables/disables generic native notifications. Requires explicit permission; off by default. Click a notification to open the panel, not a specific chat. Quit is also in Settings.
- The footer separates page status and the unread indicator, distinguishing unknown from zero. Loading progress and Retry are provided for web navigation failures.
- The native frame follows macOS appearance; WhatsApp Web keeps its own theme and navigation. No extra web tabs or CSS injection. Open in browser uses a separate session.

WhatsPulse loads the WebView at app launch to monitor unread activity, even before the panel opens. Samples every eight seconds (with timer tolerance). Notifications fire only when a known title count increases while the panel is closed. No startup alert, no alert when the count stays unchanged, and no guarantee of delivery. Hidden WebKit content may be throttled; title and DOM formats may change.

## Auto-start (opt-in)

```sh
make enable-whatspulse-login
make status-whatspulse-login
make disable-whatspulse-login
```

Uses a per-user GUI LaunchAgent with no sudo or KeepAlive. Installing alone does not enable login launch. WhatsPulse is not installed by aggregate make install while experimental.

## Privacy and limitations

Website data remains in the local WebKit store; traffic goes to WhatsApp Web and its resources. No app-specific message database. The small JavaScript probe reads document.title, checks for a rendered chat-list element and navigator.onLine; reply action only focuses a visible composer. No chat text or contact names are collected, stored or displayed outside WhatsApp Web. Notifications contain no sender or message text. Top-level embedded navigation is limited to the HTTPS WhatsApp Web host; explicitly clicked external web links open in the system browser.

This is an independent wrapper, not an official Meta application. Unsupported-browser screens, calls, attachments, session persistence, exact unread semantics and background delivery are not guaranteed. WebKit subprocesses may use significant RAM. The Safari-style user agent uses the installed Safari version when available but does not add unsupported browser features.

Use WhatsApp logout or revoke the linked device on your phone before uninstalling to end its session. `make uninstall-whatspulse` disables the login agent and removes the app, not its persistent WebKit data.

## Validation

`make test-whatspulse` builds the app, checks plist metadata, runs navigation/unread policy and presentation tests and validates the login-agent template. Manual target-Mac acceptance:

1. Menu icon, no Dock icon, keyboard input, QR pairing, send/receive and session across restarts.
2. With the panel closed, receive a message from a previously read chat. Verify title count, badge and opt-in notification; click it to reopen. Repeat with an already unread chat (no increase may be reported).
3. Confirm no notification on first baseline, no chat content on notification, and no stale badge after logout/reload/failure.
4. Switch all three size presets, reopen, restart, and check chat readability, size clamping, keyboard focus and the migrated compact preference. Test pin/unpin, Settings, Cmd+R, native appearance and the unchanged site theme.
5. Select a test chat, click reply arrow or Cmd+Shift+R; type and send manually. Check behavior with no selected chat.
6. Enable login, check status, log out/in, confirm the tool launches without opening a panel; disable login and verify removal.
7. Test offline/reconnect, Retry, external links, quit and measure idle RAM/CPU with panel closed. Check that the footer distinguishes an unavailable unread indicator from zero, including after logout.

No live validation has yet been performed. Report unsupported-browser screens and macOS/Safari versions without QR codes, cookies or message contents.
