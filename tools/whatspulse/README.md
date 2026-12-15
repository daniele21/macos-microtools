# WhatsPulse (experimental v0.2)

Native AppKit menu bar wrapper around the official https://web.whatsapp.com/ using WKWebView. No Electron, Node, unofficial protocol, message content extraction, analytics or third-party backend. macOS 13+ and Command Line Tools.

## Install

```sh
make test-whatspulse
make refresh-whatspulse
```

Open the speech bubble icon in the menu bar. On first open, use WhatsApp on your phone → Linked devices → Link a device and scan the QR code. Select a chat and type/send a reply in the official web interface. Click the icon or outside the panel to close it. The same WebView is retained while the app runs; its persistent WebKit store is intended to keep the linked session across restarts.

## Controls

- Fixed 56-point menu bar item with unread title indicator: `–` = unknown, `0` = no reported unread activity, up to `99+`. The indicator is WhatsApp's own title count, not a guaranteed number of individual messages.
- Reply arrow / Cmd+Shift+R focuses the currently selected chat composer, when the expected DOM element is present. If not, click the composer manually. Never selects a recipient, inserts text or sends automatically.
- Resize arrow toggles compact (610 × 550 pt, 85% web zoom) and full (840 × 640 pt, 100% zoom) modes; choice persists. Both sizes are bounded by available screen space.
- Bell enables/disables generic native activity notifications. Requires explicit permission; off by default. Click a notification to open the panel, not a specific chat.
- Standard macOS editing shortcuts (Cmd+V/C/X/A/Z and Cmd+Shift+Z) are routed through the native responder chain while the WebView has focus.
- Reload, open in browser (separate browser session) and quit.

WhatsPulse loads the WebView at app launch to monitor unread activity, even before the panel opens. Samples on title changes and panel open/close, with an eight-second fallback timer (with tolerance). The panel assigns native WebView focus on show and releases it on close. WhatsApp itself determines read receipts; no synthetic visibility events or forced read actions. Notifications fire only when a known title count increases while the panel is closed. No startup alert, no alert when the count stays unchanged, and no guarantee of delivery. Hidden WebKit content may be throttled; title and DOM formats may change.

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

`make test-whatspulse` builds the app, checks plist metadata, runs navigation/unread policy tests and validates the login-agent template. Manual target-Mac acceptance:

1. Menu icon, no Dock icon, keyboard input, QR pairing, send/receive and session across restarts.
2. With the panel closed, receive a message from a previously read chat. Verify title count, badge and opt-in notification; click it to reopen. Repeat with an already unread chat (no increase may be reported).
3. Confirm no notification on first baseline, no chat content on notification, and no stale badge after logout/reload/failure.
4. Switch compact/full, reopen, restart, and check chat readability and keyboard focus.
5. Select a test chat, click reply arrow or Cmd+Shift+R; type and send manually. Check Cmd+V/C/X/A/Z and Cmd+Shift+Z in the composer, including after closing/reopening. Verify the unread badge and read receipt with confirmations enabled on both accounts; confirm hidden chats are not marked read by the wrapper. Check behavior with no selected chat.
6. Enable login, check status, log out/in, confirm the tool launches without opening a panel; disable login and verify removal.
7. Test offline/reconnect, external links, quit and measure idle RAM/CPU with panel closed.

No live validation has yet been performed. Report unsupported-browser screens and macOS/Safari versions without QR codes, cookies or message contents.
