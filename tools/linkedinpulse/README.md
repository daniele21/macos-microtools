# LinkedInPulse (v0.1)

An independent, native menu-bar viewer for LinkedIn using AppKit and one persistent WKWebView. macOS 13+, Command Line Tools only. No Gmail, API tokens, external SDKs, backend, or credential handling outside WebKit. Not affiliated with LinkedIn.

## Install / refresh

```sh
make test-linkedinpulse
make refresh-linkedinpulse
```

The app lives at ~/.local/opt/LinkedInPulse.app. The refresh target stops and relaunches only LinkedInPulse. For login launch, optionally add the installed app under System Settings > General > Login Items. Installation does not change login settings.

## Usage

- Click the compact fixed-width monochrome "in" icon. Sign in directly in the web view.
- Notifications, Messages, Network and Feed navigate the same persistent view. Open hands the current URL to your default browser (its session is separate). Refresh is manual.
- Closing the notification page returns the view to the feed, to avoid intentionally opening or keeping the notifications page as a background monitor. Other pages and authentication flows are preserved.
- A red dot appears only on a positive notification signal. No dot does NOT mean zero if the tooltip says unavailable/unconfirmed. The dot is never cleared simply because the popover was opened.
- WebKit's default website data store retains the website session between launches; sign out on LinkedIn to end it.

## Badge modes and limitations

Default: observes the native WebKit page title, accepting only explicit numeric notification-specific English/Italian titles. A generic numbered title may include messages and is deliberately ignored. LinkedIn may not expose a compatible title at all.

Optional: the Experimental badge checkbox (off initially) enables a local read-only check of the site's existing notification navigation badge. The opt-in prompt describes the account/terms risk. No content, names or messages are read, stored, or exported. The check is restricted to the LinkedIn HTTPS origin, at most approximately once per 15-second timer tick plus page/navigation changes. No automated refresh, network calls, clicks or private endpoints. An unrecognized or missing indicator is unknown, not zero. LinkedIn's live DOM has not been validated; markup changes, localization, WebKit background throttling and expired sessions can prevent updates. This is not a guaranteed push notification service.

LinkedIn restricts scraping and automated activity: https://www.linkedin.com/help/linkedin/answer/a1341543 . Even a limited badge inspection may be restricted; leave it off unless you accept that risk. No bypass of authentication or challenges. External OAuth sign-in or a browser challenge may require a regular browser and may not transfer a session into the app.

## Validation

```sh
make test-linkedinpulse
```

Tests cover strict title parsing, unknown state and origin/auth routing; on macOS the target additionally builds/signs the bundle and checks its Info.plist. Manual acceptance on an authenticated Mac:

1. Verify icon in light and dark menu bars, constant width, no Dock icon.
2. Open, sign in, close and restart; check session persistence.
3. With the optional badge off, confirm generic titles never produce a red dot.
4. If you choose to enable experimental mode, ask a trusted contact for a notification while the app is on Feed; compare with the visible LinkedIn badge, then open notifications and return to Feed. Confirm unknown rather than false zero if the markup is unsupported.
5. Verify session expiration and offline/error recovery using manual Refresh; disable experimental mode and confirm it stops DOM checks.

A live authenticated smoke test and macOS UI validation are still required.
