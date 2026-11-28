# WhatsPulse (experimental v0.1)

A native AppKit menu bar wrapper around the official https://web.whatsapp.com/ using WKWebView. No Electron, Node, unofficial protocol, message scraping, analytics, or third-party backend. macOS 13+ and Command Line Tools.

## Install

From the repository root:

```sh
make test-whatspulse
make refresh-whatspulse
```

Click the speech bubble icon in the menu bar. On first open, use WhatsApp on your phone → Linked devices → Link a device and scan the QR code. Select a chat and type/send a reply in the official web interface. Click the icon or outside the panel to close it. The same WebView is retained while the app runs; the persistent WebKit store is intended to keep the linked session across restarts. The header includes reload, open in browser (separate browser session) and quit.

WhatsPulse is opt-in and not installed by the aggregate install target. No auto-start is configured.

## Privacy and limitations

Website data remains in the app's local WebKit store, and traffic goes to the WhatsApp Web service and its resources. No app-specific message database or JavaScript bridge. This is an independent wrapper, not an official Meta application. Only the HTTPS WhatsApp Web host is permitted as top-level embedded content; explicitly clicked external web links open in the system browser. The app does not read or log message content. No native unread count, notifications, calls, attachments guarantee, background delivery guarantee or browser compatibility guarantee in this MVP. WebKit subprocesses may use significant RAM; measure locally. The Safari-style user agent is derived from the installed Safari version when available; this does not add unsupported browser features.

Use WhatsApp's logout or revoke the linked device on your phone before uninstalling if you want to end its session. `make uninstall-whatspulse` removes the bundle, not its persistent WebKit data.

## Validation

`make test-whatspulse` compiles the app, checks its plist and runs navigation allowlist tests on macOS. Manual acceptance (not covered by unit tests):

- Menu icon appears without Dock icon; popover can be reopened and accepts typing.
- QR appears, linking succeeds, chats load and a message to a test contact can be sent and received.
- Closing/reopening preserves selected chat, and quitting/relaunching retains the linked session.
- Reload recovers after offline/online transition; external clicked link opens in the browser; app quits cleanly.
- Check normal and small display sizes, and idle CPU/RAM with popover closed.
- Explicitly check background reception while the popover is closed. No push notification or delivery guarantee is implied.
- If WhatsApp shows an unsupported-browser screen or fails to link, use the browser button and report macOS/Safari versions, without QR codes, cookies or message content.

Do not consider the MVP validated until these tests pass on the target Mac.
