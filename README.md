# Nudge

**A light tap on the shoulder, just when you need it.** A macOS menu bar app that shows notifications sent over HTTP by local tools as banners and beside the cursor.

- **Banner**: a rounded card at the top centre of the screen (by default the screen with the mouse, just below the menu bar; the Display setting chooses the screen, and Position can move it to the top right or top left). The default for `action` and `failure`. Banners stack in a top area and a feed pile, as described under "Banner area" below.
- **Cursor toast**: a small rounded card that sits below and to the right of the mouse cursor and follows it. It disappears after 4 seconds by default. The default for `done` and `info`. A new toast does not cover the previous one; toasts stack downwards with 6pt gaps (newest at the bottom) and follow the cursor together as one column. Up to 4 are shown; the rest wait in a queue and join the bottom when space frees up. Each toast is timed separately from the moment it appears, and when one disappears those below slide up over about 0.4 seconds to fill the gap (with Reduce Motion they jump into place once the leaving toast has faded). The same `key` updates the content and count in place, wherever it is in the column, and restarts the timer. Each toast has a ring at its right-hand end showing its remaining time (it shrinks from the moment the toast appears and starts afresh on a merge). If there is not enough room below the cursor, the column stacks above it.
- **Question**: add `buttons` and it becomes a banner with buttons that collects a person's answer. The sender either waits for the response (`wait`) or reads the answer with `GET /notify/<id>`. See "Questions" below.
- **System notification**: include `system` in `styles` to send it to macOS Notification Centre as well. This only works when running as Nudge.app. See "System notifications" below.
- If the same `key` is on screen or in the queue, nothing new is stacked: the content changes in place and the "×N" count goes up.

## Banner area

Banners stack in two sections at the top centre of the screen chosen by the Display setting (the default, Follow mouse, means the screen with the mouse); Position and Offset from top can change this (see "Settings" below). Cards are 400 wide, or 360 on screens narrower than 1280pt. With a single-screen setting, the area stays on the screen chosen when it first appeared from empty; once everything has gone, the next notification appears on a screen chosen again by the Display rule at that moment (by default, the screen with the mouse then). All displays shows it on every screen at once.

**Cards**: every value on a card has its name in front of it, on questions and ordinary banners alike: From (`source`), On (`host`, left out for this Mac) and Ref (`ref`). A value that was not sent leaves out its name too. When there is not enough width, On is truncated and then left out, then Ref; From stays the longest. A group card names only what all its members share. There are two layouts, chosen with Card layout in the settings window.

- Compact (default): the icon on the left; beside it the named values with the time left at the right-hand end, then the title, the body and the buttons at the bottom right. With no named values the title comes first and the time left is at the right-hand end of its row. Buttons that do not fit side by side stack vertically.
- Split: a one-line strip across the top with a small icon, the named values and, at the right-hand end, the time left; the title and body across the full width; and the buttons as cells filling the bottom of the card, side by side, or stacked if a label does not fit. With neither named values nor a time, there is no strip and the icon stands to the left of the title.

**Top area (Decide)**: questions and `durationMs: 0` banners. No time runs here. A question closes only through one of its own buttons; a persistent banner closes with Close, by opening its link, or by swiping it away (the Swipe to dismiss setting). Up to 2 cards are expanded (oldest first, side by side around the centre of the screen; on a narrow screen they wrap to the next line) and the rest collapse into an "N more" row. Clicking the row expands them, as far as the screen height allows, for 15 seconds ("Show less" collapses them again), and feed cards do not push them out. The feed keeps running underneath even while there are persistent banners.

**Feed pile (Feed)**: timed banners.

- Only the front card is fully visible, and only its time runs. Up to 2 thin strips show behind it (at 96% and 92% size, faded), and a "+N more" pill below counts all the cards behind, including those shown as strips. When the front card finishes, the next one comes forward and its time starts then. When the front card leaves (swipe, Close, time up, open), a new card does not pop in; instead the strip behind grows into the front position as it rises, and the remaining strips each move one place forward. When a card is removed from the expanded list, the cards below slide up.
- Time ring: a card whose time is running (the front of the feed, or a question with an expiry) shows a small circular countdown, 14pt in diameter, with the time left written beside it ("24h left", "2:00 left", "0:08 left"). An arc in the kind's colour (failure red, action orange, done green, info blue) is drawn clockwise from 12 o'clock over a faint base circle, and its length is the proportion remaining. As time passes the arc retreats towards 12 o'clock and empties. For a question it is the proportion of the whole expiry window. The text gives whole hours down to 10 hours ("24h left"), then hours and minutes ("9h 59m left", or "2h left" on the hour), minutes below 1 hour ("59m left"), and minutes and seconds from 10 minutes ("10:00 left"). It is always rounded up to the smallest unit shown and read out in words by VoiceOver, with the last 10 seconds in the kind's colour. It is rewritten only when the text changes, and after waking from sleep. When a merge on the same key restarts the time, the ring starts afresh too. While time is stopped, because of a hover, the user being away or the list being expanded, the ring stays where it is and dims; in the last 3 seconds it blinks gently once. Cards without a time limit, and cards that are not at the front, have neither ring nor text. A long title or named value is truncated first; the ring and time are never cut off. The old bar under the card made it hard to judge how much was left, so it was replaced with the ring.
- Order: priority is `failure` > `action` > `done`, `info`. Within the same priority, `action` and `failure` are first come, first served (fifo), while `done` and `info` show the newest first (lifo). A request's `order` can change this for that notification only. A higher-priority card goes straight to the front, and the card that was there pauses, keeping its remaining time.
- Hovering only stops the time. Clicking "+N more" expands up to 6 cards (it collapses when you click "Show less", or 1 second after the mouse leaves), and time stays stopped while expanded. The order is frozen while you hover or expand, so cards arriving meanwhile are only counted as "N new", and are slotted into place when you finish (or after 10 seconds).
- The limit is 20 cards. On overflow, the oldest arrival other than the front card is dropped (it was recorded in the recent list on arrival, although that keeps only the last 10).
- Time only runs while the card is fully visible and the user is present. It stops after more than 30 seconds without input, when the screen is locked or when the Mac is asleep, and on return the front card stays visible for at least 5 seconds.

**Burst grouping**: when 3 or more banners with the same group key arrive within 1.2 seconds, they are replaced by a single group card. The group key is the request's `group`, or failing that `source` and `host` (this Mac if there is none). With neither `source` nor `group`, nothing is grouped. Persistent banners are not grouped either.

- The title is the name of the group or sender followed by a count by kind, and the body lists up to 3 failure titles. The colour is that of the most severe kind (failure > action > done > info), and the display time is that kind's default.
- For 10 seconds after the last one received, it accepts more with the same key (the time restarts, as with ×N).
- Clicking the card expands the list inside it (up to 5 rows, most severe kind first). Clicking again collapses it.

**Missed**: when an `action` or `failure` card leaves the screen without having been fully visible for 3 seconds (or its display time, if shorter) while the user was present, it is collected as "missed". This includes those dropped on overflow and those received during Do Not Disturb. Cards a person closed and cards folded into a group are not missed. When both sections are empty, a "● Missed N" pill appears where the banners go; clicking it shows the missed cards again with fresh timers and clears the list. The pill is not shown during Do Not Disturb. The menu bar stays as it is, and missed notifications remain in the recent list as usual.

**Do Not Disturb**: questions still appear. Otherwise, as before, neither banners nor cursor toasts are shown; they are only kept in the recent list. Banner `action` and `failure` are collected in Missed.

**Accessibility**: a VoiceOver announcement is sent when a new card appears (high priority for questions and `failure`). Only one is spoken every 2 seconds, and anything arriving in between is appended as "and N more notifications". With Reduce Motion on, cards fade without sliding (when a card behind rises, it only cross-fades), the time ring does not shrink smoothly but changes its arc at intervals of 1 second or more and does not blink; with Reduce Transparency on, cards are drawn opaque.

## Questions

Adding `buttons` to a request turns it into a question. It puts up something a person has to choose, and the sender receives the answer and carries on.

- They stand in the top area (Decide), oldest first. They do not close after a display time: an open question closes when it is answered with one of its buttons (on the card or in Notification Centre), when it expires (`expiresInMs`) or when the sender withdraws it. There is no Close or swipe to dismiss. Clicking the card only opens the link, if there is one, and does not close it.
- The buttons are on the card. The `default` role is the highlighted button (far right), `cancel` is at the far left, and `destructive` has red text. To prevent mis-clicks, the buttons are disabled for 500ms after the card appears.
- The sender, host and ref are shown as on any other card, with the time left until expiry (see "Cards" and "Time ring" above). Once the question is finished, its outcome takes the place of the time left.
- On expiry the buttons are disabled and "Expired" is shown for 1.5 seconds before closing. If the sender withdraws it (`DELETE`), "Answered elsewhere" is shown for 1.2 seconds before closing.
- The outcome is kept in the recent list ("Answered: Yes", "Expired", "Answered elsewhere"). "Show Again" on a finished question shows a card with just the outcome and no buttons (no answer is collected again). If the question is still open, the collapsed top area is expanded.
- They appear even during Do Not Disturb. Questions are not grouped by burst, not merged by `key`, and do not go to Missed.
- There can be at most 20 open questions in total and 5 per `source`. Beyond that, 429.
- The result (answered, expired, withdrawn) can be read with `GET /notify/<id>` for 10 minutes after it ends, and after that it is 404.
- Quitting the app discards open questions (they are not saved).
- With `system` in `styles`, the question is also sent to Notification Centre with its buttons. See "System notifications" below.

## System notifications

Including `system` in `styles` (on its own or with `banner` or `cursor`) sends the notification to macOS Notification Centre (UserNotifications). `style: "system"` is accepted too.

- **This only works when running as Nudge.app.** The unbundled executable (`.build/release/Nudge`) cannot send system notifications. In that case the request is accepted but `system` is removed; if `system` was the only style, it is shown as a banner, and `"warning":"system notifications need Nudge.app"` is added at the top level of the response. For building the app, see "Build" below.
- **Permission**: when the first `system` request arrives, macOS asks whether to allow notifications from Nudge. Under "macOS Notifications" on the General tab of the settings window you can see the current status (Checking…, Not requested, Allowed, Allowed (alerts), Allowed (no banners), Allowed (delivered quietly), Turned off in System Settings, Unavailable), and the button does whatever suits that status. If permission has not been requested yet, "Allow notifications…" asks in advance; if it is turned off, "Show me how" brings up a guide; once it is on there is no button, and System notification under "Try it" on the Appearance tab sends one.
- **Permission guide**: if you declined the permission prompt or turned it off in System Settings, Nudge opens the Nudge notification page in System Settings directly and shows a small glass card at the top right of the monitor that page is on. The card does not take focus, and shows brief steps for turning on "Allow notifications" with a small picture of the switch turning on (a still picture with Reduce Motion on). While it is up it re-reads the permission every second; once it is on it briefly shows "Notifications are on" and closes, and the status in the settings window follows. It closes by itself after 3 minutes or when you quit System Settings. From the settings window button it appears every time you press it; from a `system` request it appears only once per run (including requests turned into banners because permission was already off at start-up). If the permission request itself ends in an error (such as a bundle with a mismatched signature), Nudge may not be listed in System Settings, so no guide is shown and only a log entry is made. The card follows if you move the System Settings window to another monitor. `system` requests that arrive while it is off are turned into banners, as when there is no bundle, with `"warning":"macOS notifications are turned off for Nudge (System Settings > Notifications)"` added. Permission is re-read on every `system` request. The response is built from the value read last, so after a change in System Settings the `warning` catches up from the following request; a send that finds permission off still falls back to a banner.
- **When sending fails**: a request that arrives before permission has been asked gets its response (`shown`) first, and permission is requested at send time. If you decline then, or it has meanwhile been turned off in System Settings, or Notification Centre does not accept it, it is shown as a banner instead. A notification that chose only `system` is shown as a banner (if it was sent with `banner` or `cursor`, it has already been seen there, so nothing changes), and an open question gets a card if there is no card to answer it with. The response has already gone out, so no `warning` is added in this case.
- **Content**: the title is `title`, the body is `body`, and the subtitle is `ref` (or else `source`, or `source (host)` when the request names a `host`). The request's `icon` (the bell or a user icon) is attached as a small picture on the right of the notification. If the picture cannot be made, it is sent without one.
- **Kind**: `action` and `failure` are ordinary (active) notifications with a sound. `done` and `info` are silent ordinary (active) notifications, so the banner appears and only the sound is absent (sending them quietly as passive meant no banner appeared at all, so this was changed). Time sensitive notifications are not used. The app would need the `com.apple.developer.usernotifications.time-sensitive` entitlement, but an app signed with that entitlement without a provisioning profile does not launch, so `scripts/bundle.sh` does not add it. As a result there is no time sensitive switch for Nudge in System Settings, and it does not break through Focus modes (the code only raises the level when macOS says time sensitive is allowed).
- **Grouping**: Notification Centre groups them by `group`, or failing that by `source` and `host`.
- **Same key**: the same `key` replaces the earlier notification in Notification Centre (they do not pile up). The `count` in the response is the count in the recent list, and at 2 or more the `status` is `merged`.
- **Link**: clicking the notification opens `url`.
- **Do Not Disturb**: Nudge's Do Not Disturb blocks system notifications too (`suppressed`). macOS Focus modes are applied by macOS separately. Questions are sent even during Do Not Disturb, like banners.
- **Recent list**: recorded in the same way as the other styles. Show Again also resends to Notification Centre if `system` was there originally (a finished question is not sent again).
- **Questions**: the question's buttons (up to 4) become the notification's action buttons. An answer chosen from the notification answers the question exactly as pressing the card's button would (the same goes for `GET /notify/<id>` and `wait`). Whichever of the card or the notification is pressed first wins; once answered, the card closes and the notification is removed from Notification Centre. The notification is also removed on expiry or if the sender withdraws it (`DELETE`). A question sent with just `styles: ["system"]` is asked only through the notification, with no card. Clicking the body of the notification only opens the link and does not answer.
- The response's `style` is `system`, and `placement` is also `system`. `system` is added to `capabilities` in `/health` only when running as Nudge.app.

## Install

Requires macOS 26 or later, on Apple silicon or Intel.

1. Download `Nudge-v<version>.dmg` and `SHA256SUMS` from [Releases](https://github.com/DokaDev/nudge/releases).
2. Check the download. In the folder that holds both files:

   ```sh
   shasum -a 256 -c SHA256SUMS
   ```

3. Open the disk image and drag Nudge to Applications.
4. Open Nudge. Unless the release notes say otherwise, the app is not notarised by Apple, so macOS blocks it the first time. Close the warning, go to System Settings > Privacy & Security, scroll down to the message about Nudge and choose Open Anyway. This is needed once per downloaded version.

Releases that are not notarised have an ad-hoc signature, which differs in every version, so macOS may ask for notification permission again after an update.

## Build

Requires macOS 26 or later and Xcode (Swift 6.2 or later toolchain).

```sh
git clone https://github.com/DokaDev/nudge.git
cd nudge
swift build -c release        # output: .build/release/Nudge
swift test                    # NotifierCore tests
```

### Building Nudge.app

To use system notifications (`system`), run it as an app bundle.

```sh
cd /path/to/nudge
scripts/bundle.sh             # output: build/Nudge.app
```

- The release build is done separately in `.build-app` (change this with `NUDGE_SCRATCH_PATH`). It does not overwrite `.build/release/Nudge`, which may be running.
- Bundle: `Contents/MacOS/Nudge` (universal executable for Apple silicon and Intel), `Contents/Info.plist` (bundle id `uk.dokalab.nudge`, version from `AppConfig.version`, `LSUIElement` so there is no Dock icon, macOS 26 or later), `Contents/Resources/AppIcon.icns` (app icon).
- Signing: `NUDGE_SIGN_IDENTITY` if set, otherwise the first "Apple Development" certificate in the keychain, otherwise ad-hoc. With a stable signature, macOS sees rebuilds as the same app and does not ask for notification permission again.
- The unbundled executable can still be used (for testing and debug runs). Only system notifications are missing.

To verify with real macOS windows and HTTP, run `node scripts/verify-notify.mjs` after a release build. It launches a test app on a separate port and shows test banners and cursor notifications for about 15 seconds. If you close the persistent test banner yourself, it verifies the manual dismissal path; if you leave it, it verifies that the banner stays beyond the default display time. Closing other banners or hovering over them may affect the timing checks. Feed time only runs while the user is present, so the run may fail after more than 30 seconds without input or if the screen locks. The test app is cleaned up automatically on exit.

### Making a release

`scripts/make-dmg.sh` packs `build/Nudge.app` into `build/Nudge-v<version>.dmg`. GitHub Actions (`.github/workflows/release.yml`) runs the same scripts.

1. Change `AppConfig.version` in `Sources/NotifierCore/AppConfig.swift` and get it onto `main`.
2. Optionally run the Release workflow by hand on `main`. It does everything except publish, and keeps the disk image as a workflow artifact.
3. Push a tag that matches the version:

   ```sh
   git tag v0.1.0
   git push origin v0.1.0
   ```

The workflow stops if the tag and `AppConfig.version` differ. Otherwise it runs the tests, builds and checks the disk image, and publishes a GitHub release with the image and `SHA256SUMS`.

Without signing secrets the app gets an ad-hoc signature. To sign with a Developer ID certificate and notarise, add these secrets to the `release` environment of the repository, and limit that environment to `main` and `v*` tags. Set all five or none: with only some of them the run fails. This path has not been tested yet, so try it with a manual run first.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_BASE64` | Developer ID Application certificate with its private key (`.p12`), in Base64 |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password of the `.p12` file |
| `NOTARY_KEY_BASE64` | App Store Connect team API key (`.p8`), in Base64 |
| `NOTARY_KEY_ID` | ID of that key |
| `NOTARY_ISSUER_ID` | Issuer ID of that key |

## Running

```sh
.build/release/Nudge
# on a different port
NUDGE_PORT=47900 .build/release/Nudge
# as an app bundle (includes system notifications)
build/Nudge.app/Contents/MacOS/Nudge
```

A hanging-sign icon appears in the menu bar, with no Dock icon. The menu:

- Server status (listening address or error)
- The 10 most recent notifications: each has a submenu
  - Show Again: shows the request again as it was received (style, kind, icon, body, link, ref, key, display time). It also works for notifications without a link. It queues as usual and merges if the key matches. The ×N and order in the recent list do not change, and because you chose it yourself it appears even during Do Not Disturb (this is also how you can view notifications received but not shown during Do Not Disturb). An item merged under the same key shows the last request. A question behaves differently (see "Questions" above)
  - Open Link: only for notifications with a `url`. Opens the link
- Do Not Disturb: when on, notifications are received but not shown on screen. They stay in the recent list. It is remembered across restarts
- Send Test Notification: one banner and one cursor toast
- Settings… (⌘,): opens the settings window. See "Settings" below
- Quit Nudge

Glass is drawn at the clearest value (0) for Nudge only, regardless of the Liquid Glass value under "Appearance" in System Settings. Notification windows never take focus, so they are always drawn with inactive glass, and lowering this value makes them less hazy. To use a different value, use Glass level in the settings window or give a number between 0 and 1, such as `NUDGE_GLASS_TINT=0.3`; to follow the system value, give `NUDGE_GLASS_TINT=system`.

There are three backgrounds to choose from (Background in the settings window, or `NUDGE_BACKGROUND=glass|clear|blur`).

- Glass (default): Liquid Glass (NSGlassEffectView). macOS only draws glass clearly in the key window. Notification panels never take focus and so never become the key window, which means they always look slightly hazy.
- Clear: a clear background drawn directly, without glass. An NSVisualEffectView `.fullScreenUI` blur is kept permanently active (`state .active`), with a faint film (12% black in Dark, 18% white in Light), a 1px white border and a light at the top laid over it. It looks the same whether or not the window is key. The material was chosen on 2026-12-23 by comparing candidates in Dark mode over a colourful test background. `.fullScreenUI` and `.popover` kept the most of the colours behind, while `.underWindowBackground`, `.toolTip` and others looked dull and grey. The blur is strong, though, so text behind does not show through, and in the same comparison it was darker than Glass in a non-key window. Glass is still the clearer of the two.
- Blur: an NSVisualEffectView `.hudWindow` blur. This is the way out if the glass effect causes problems. Running with `NUDGE_NO_GLASS=1` also gives Blur.

## Settings

Open it with Settings… (⌘,) in the menu. There is only ever one window, and it comes to the front when opened. There are three tabs. General has the port and the macOS Notifications status; Appearance has the "Try it" buttons with a preview (at the top) and Card layout, Position, Display, Offset from top, Horizontal offset, Swipe to dismiss, Background and Glass level (below); Icons has the icon list and adding user icons.

| Item | Environment variable | When it applies |
| --- | --- | --- |
| Port (1024 to 65535) | `NUDGE_PORT` | As soon as you press Apply. It starts listening on the new port first, then closes the old one. If the new port cannot be opened, the old port stays in use and nothing is saved |
| Position (Top centre, Top right, Top left) | `NUDGE_POSITION` (top-center, top-right, top-left) | Immediately. Cards on screen move to the new place too |
| Display (Follow mouse, Focused window, Main display, All displays, names of connected screens) | `NUDGE_DISPLAY` (mouse, focused, main, all, screen UUID) | Immediately. Cards on screen move to the new screen, or are shown on and removed from each screen |
| Offset from top (0 to 300 pt) | `NUDGE_TOP_OFFSET` (0 to 300) | Immediately. Cards on screen move to the new place too |
| Horizontal offset (-300 to +300 pt) | `NUDGE_SIDE_OFFSET` (-300 to 300) | Immediately. Cards on screen move to the new place too |
| Swipe to dismiss (Auto, Right, Left, Up, Off) | `NUDGE_SWIPE` (auto, right, left, up, off) | Immediately, from the next swipe |
| Card layout (Compact, Split) | `NUDGE_CARD_LAYOUT` (compact, split) | Immediately. Cards on screen are redrawn in place; a question keeps its state and time left |
| Background (Glass, Clear, Blur) | `NUDGE_BACKGROUND` (glass, clear, blur), `NUDGE_NO_GLASS` | From notifications shown after the change |
| Glass level (Transparent 0 to Tinted 1, Use system setting) | `NUDGE_GLASS_TINT` | Requires a restart. A Relaunch Nudge button appears in the window. Only used when Background is Glass; with Clear or Blur the control is disabled |

- The icon style (app icon style, or symbol only) is not offered in the settings window. To change it, use the `NUDGE_ICON_STYLE=symbol` environment variable.
- Precedence is environment variable (if present) > value saved in the settings window > default. A control set by an environment variable is locked and shows "Set by NUDGE_… environment variable".
- For the Background environment variable, `NUDGE_BACKGROUND` comes first. If it is empty or not glass, clear or blur, it is treated as absent (an unknown value logs a warning at start-up and is also reported under Background in the settings window), and the choice is made in the order `NUDGE_NO_GLASS` (1, true or yes means Blur, any other non-empty value means Glass), saved value, default Glass.
- Position and Offset from top let you move the banners clear of anything else at the top centre of the screen. The whole area (top area, "N more" row, the front feed card and the strips behind, "+N more" pill, Missed pill) moves together.
  - Top centre (default): the centre of the screen, as before.
  - Top right, Top left: aligned to a column 16pt in from that edge of the screen. Top area cards are laid side by side inwards from the first card at that edge (if they overflow, the next line starts at the same edge), and the feed and pills align to the same edge as the first card.
  - Offset from top: added to the default margin of 24pt. 0 is the current position. The number of top area cards to expand is calculated with this margin taken off, so the front feed card is not pushed off the bottom of the screen. On very short screens, only up to half the screen height is used for the margin.
  - Horizontal offset: moves the whole area horizontally. In any position, a positive value (+80 pt) goes right and a negative one (-40 pt) goes left. With Top centre the centre of the area moves by that much; with Top right and Top left it moves by that much from the 16pt margin column (-80 at Top right is 96pt in from the right edge). It is clamped so that no element goes off screen, so pushing outwards from an edge position only goes as far as using up the 16pt margin and touching the screen edge (+300 at Top right sits against the right edge). Clamping treats the whole area as one block (so the top area row and the feed column do not come out of line). As a result, it may move less when several cards stand side by side in the top area.
  - The same rule applies on every screen (which screen shows the area is decided by Display, below). The preview only shows the appearance, not the position. Banners shown with "Try it" appear in the new position.
  - An environment variable that is empty or unreadable is treated as absent, and the choice is made in the order saved value, default (an unreadable value is also logged as a warning at start-up and reported in the settings window). If `NUDGE_TOP_OFFSET` is a number but out of range it is clamped to 0 to 300, and `NUDGE_SIDE_OFFSET` to -300 to 300.
- Display is the screen on which the banner area (top area, feed pile, strips, pills, Missed pill) appears. Cursor toasts follow the mouse regardless of this setting, and macOS decides where its system notifications go.
  - Follow mouse (default): the screen the mouse was on when the area first appeared from empty. It stays on that screen until everything has gone (the previous behaviour).
  - Focused window: the screen that the front app's frontmost ordinary window covers most widely when the area first appears. If no window is found, the screen with the mouse. It also stays until everything has gone. Window positions are read with CGWindowList, and no Screen Recording permission is needed.
  - Main display: the primary screen. This is the screen that has the menu bar under "Displays" in System Settings (the screen with the coordinate origin, the first in NSScreen.screens). It is different from NSScreen.main (the screen with the key window).
  - All displays: shows the same area on every connected screen at once. There is only one board state, so closing, swiping, opening, answering a question, "+N more", "N more", the Missed pill or expanding a group on any screen changes all screens together. Hovering over the feed on any screen stops the time. The rising motion from the strips runs on each screen. Plugging in a screen shows the area there too, and unplugging it removes that screen's area.
  - Screen names (at the bottom of the list): just that one screen. It is saved as the screen UUID (CGDisplayCreateUUIDFromDisplayID), so the same screen is found again after replugging. If it is not connected, the main screen is used, and the settings window list shows "(not connected)" with an explanation. Plugging it back in moves the area to that screen.
  - Two monitors of the same model without serial numbers may be given the same UUID by macOS. Even then, All displays, Follow mouse and Focused window treat the two screens separately. A UUID cannot tell them apart, though, so only the first screen appears in the list, and choosing it shows the area on that first screen. Screens for which no UUID can be obtained (some virtual screens) cannot be saved and do not appear in the list.
  - When the screen in use changes (Display is changed, or the screen it was staying on is removed), cards on screen move to the new screen without appearing afresh. A question card's button lock is not reapplied either (if it moves to a screen with a different card width, that card appears afresh). With All displays, when a screen is newly plugged in, the cards on that screen appear afresh, and question cards restart from the 0.5 second lock on that screen only.
  - Main display and screen names choose again when the screen configuration changes. Follow mouse and Focused window choose again only when the screen they were staying on is removed. Changing the resolution repositions the cards on screen to fit the new size.
  - Position, Offset from top, Horizontal offset and Swipe to dismiss use the same settings on every screen, fitted to that screen's size. The preview is unaffected by this setting.
  - A screen UUID given to `NUDGE_DISPLAY` is case-insensitive. If it is empty, or neither a keyword nor a UUID, it is treated as absent, and the choice is made in the order saved value, default (an unrecognised value is also logged as a warning at start-up and reported in the settings window).
- Swipe to dismiss is the direction in which you swipe a banner away with two fingers.
  - Auto (default): right for Top centre and Top right, left for Top left. Right, Left and Up are that direction regardless of position. Off means no swiping away (the card does not take scrolling).
  - The card follows your fingers along that axis (up to the point where the card's trailing edge would pass the cursor), and the threshold for dismissal is the same in every direction (70pt, or 30pt or more with a quick flick). When dismissed, it slides away in that direction and disappears. A signal that moves further on the other axis is ignored, and the direction is judged by finger movement whether natural scrolling is on or off.
  - It applies to banners only. Open questions cannot be swiped away under any setting. The direction is read when a swipe starts, so a change takes effect from the next swipe.
- Card layout is how a banner card is arranged (see "Cards" above). It is the same on every screen and does not affect cursor toasts. If `NUDGE_CARD_LAYOUT` is empty or not compact or split, it is treated as absent, and the choice is made in the order saved value, default (an unknown value is also logged as a warning at start-up and reported in the settings window).
- If the LaunchAgent plist supplies `NUDGE_PORT`, the port field is locked. To change the port in the settings window, remove this value from the plist.
- If you change the port, the senders have to be changed too. Unless given `NUDGE_PORT`, they send to 47817.
- AppKit reads Glass level only once, at start-up. Changing `NSGlassTintAmount` in the argument domain or app domain while running did not affect newly created glass (compared in both directions between 0 and 1 with a test tool). So it is applied by restarting. If launched by the LaunchAgent, this is done with `launchctl kickstart -k`; if launched by hand, the same executable is launched again with the same arguments.
- "Try it" is pinned at the top of the Appearance tab (only the items below scroll). Each button shows one case on screen at once, with the settings in force: Cursor toast, Done, Failed with link, Group of four (gathered into one card), Yes or no question, Question with choices, Stacked buttons and System notification.
  - They come from `Nudge`, go in where requests from the HTTP server do and keep the default display times; questions expire after 30 seconds. Pressing the same button again replaces what it showed. Different cases are never merged or grouped with each other.
  - As you asked for them yourself, they go in front of notifications that are waiting, appear even during Do Not Disturb, and are kept neither in the recent list nor in Missed. Clear takes them all away.
  - System notification is disabled in the unbundled executable and when notifications are turned off for Nudge in System Settings. The reason is written beside it.
- The preview under the buttons shows the case pressed last, drawn by the same views in the same kind of panel as real notifications. Its time left starts again when it runs out. The panel is a child window of the settings window, so it follows when you move it; it never becomes the key window. No text is drawn on the colourful background behind, except for System notification, which macOS draws itself. Switching to another tab or closing the window removes the panel, and changing Card layout, Background or the swipe direction rebuilds it. The glass clarity is the value from when Nudge started.
- Settings are stored in the UserDefaults domain `uk.dokalab.nudge`, on disk as `~/Library/Preferences/uk.dokalab.nudge.plist`. For the unbundled executable, `UserDefaults.standard` is the executable name (`Nudge`), so it opens a suite with a fixed name; for Nudge.app the bundle id is the same name, so `UserDefaults.standard` is this very domain. Since 2026-12-28 the Do Not Disturb state (`doNotDisturb`) is kept here too. Both ways of running read the same values. Values previously in the `Nudge` domain (`Nudge.plist`) are moved once at first start-up (keys already in this domain are not overwritten) and the marker `migratedLegacyDefaults = 1` is left. The old domain is not deleted. To inspect and reset:

```sh
defaults read uk.dokalab.nudge
defaults delete uk.dokalab.nudge   # reset everything to defaults
```

Deleting the domain also removes the migration marker, so at the next start values still in the old `Nudge` domain are copied back.

### User icons

The only icon built into the app is `nudge` (a white bell on a purple tile). All the others are user icons, added and removed without rebuilding the app; none are supplied with it. The Icons tab of the settings window:

- Built-in: one row, `nudge`. Used when `icon` is omitted or the name is unknown.
- My Icons: the icons in the folder. Each row has a style menu (background and size) to change how it is drawn, and Remove deletes it. Show in Finder reveals the icon folder.
- Add Icon…: enter a name, pick a picture with Choose Image… or drag it onto the dashed box, choose a Style, then Add. The preview is drawn in the chosen style. If the name is left empty, it is made from the file name. If the name already exists, the button changes to Replace, and Style follows that icon's style until you choose a Style yourself.

Naming rule: `^[a-z0-9][a-z0-9-]{0,31}$` (lowercase English letters, digits and hyphens, up to 32 characters, not starting with a hyphen). `nudge` cannot be used. Requests are case-insensitive.

#### Sidecar (how it is drawn)

`<name>.json` beside `<name>.png`. Adding an icon or changing its style in the settings window writes this file, and editing it by hand takes effect straight away.

```json
{"style": "tile", "tile": "orange", "scale": 0.64}
```

- `style`: `tile` (the picture is placed on a rounded tile, inside a box of size `scale`, keeping its aspect ratio) or `fill` (the picture fills the square with no tile, for app icons that include their background).
- `tile`: `dark` (dark solid colour), `purple` (Nudge purple, top to bottom), `orange` (orange, top to bottom), `magenta` (`#C925D1`), or a single `#RRGGBB` colour. Not used with `fill`.
- `scale`: a number between 0.2 and 1. The settings window menu offers 64%, 80% and 100%, and if you wrote another value, that value is kept in the menu too.
- Omitted keys take their defaults (`tile`, `dark`, 0.64). Unknown keys are ignored. If the sidecar is missing, is not JSON, has a wrong value for a known key or exceeds 4 KB, the whole sidecar is ignored and the icon is drawn in the default style (64% on a dark tile).

Pictures: PNG, JPEG, HEIC, TIFF, GIF (first frame) and PDF (first page), up to 10 MB. Even a small file is rejected if a side exceeds 16384 pixels or it exceeds 50 million pixels (50 MP). SVG works only when macOS can read it with NSImage. If it cannot be read, the reason is shown and nothing is saved. On saving, it is scaled to fit within 256x256, keeping the aspect ratio (smaller ones are left as they are; PDFs are drawn to fit 256), and converted to PNG. The original file is copied, so you may delete it.

Icons are stored at `~/Library/Application Support/Nudge/icons/<name>.png`, and this folder is the source of truth. It is re-read at start-up, on adding and removing, and whenever the folder or a PNG in it changes (once it has been quiet for 0.3 seconds after the change), so a PNG with a valid name that you add, overwrite or delete by hand takes effect as soon as the write finishes. If you delete or move the folder, an empty one is recreated in the same place and watching continues. Files added by hand pass the same size limits and are read scaled to fit within 256x256 (the file itself is left alone). `nudge.png`, files whose names break the rule, and files that cannot be read as a picture or exceed the size limits are not counted. A test copy can use a different folder with `NUDGE_ICONS_DIR`.

How it is drawn: in the app icon style (App icon) it is drawn according to the sidecar (without one, placed at 64% size, keeping its aspect ratio, in the centre of a dark solid rounded tile), with the kind badge added at the bottom right. The only icon drawn in code is `nudge`. The Symbol style (`NUDGE_ICON_STYLE=symbol`) draws only the kind symbol, as before. The recent notifications menu shows only the kind symbol, and Show Again redraws with the icon that exists at that time. If the icon has been deleted in the meantime, it is drawn as `nudge`.

## HTTP

| Method | Path | Description |
| --- | --- | --- |
| `POST` | `/notify` | Send a notification. `Content-Type: application/json`, body up to 64KB |
| `GET` | `/health` | Check that it is alive. The `capabilities` array lists the available features (currently `questions`, `order`, `group`, `missed`, plus `system` when running as Nudge.app) |
| `GET` | `/notify/<id>` | Read a question's state. With `?wait=N` (0–55 seconds) it waits up to N seconds for an answer or expiry. If the response to the `POST` was `open`, wait again or read it by id; this can be done any number of times, and other requests are not blocked while it waits |
| `DELETE` | `/notify/<id>` | Withdraw a question, for instance when it has already been answered somewhere else. Calling it repeatedly has the same effect |

A request needs only a `title`:

```sh
curl -sS http://127.0.0.1:47817/notify \
  -H 'Content-Type: application/json' \
  -d '{"title":"Hello"}'
```

Request body:

| Field | Required | Description |
| --- | --- | --- |
| `title` | Yes | String, up to 120 characters |
| `body` | | String, up to 500 characters. Up to two lines are shown on a banner |
| `kind` | | `action` \| `failure` \| `done` \| `info` (default `info`) |
| `styles` | | An array of one or more display styles, such as `["banner", "cursor"]`. `banner` \| `cursor` \| `system` (macOS Notification Centre, see "System notifications" above). Duplicates are removed. Specifying it together with `style` is 400 |
| `style` | | `banner` \| `cursor` \| `system`, kept for compatibility. If both `styles` and `style` are omitted, `kind` decides (`system` is never chosen) |
| `durationMs` | | Integer milliseconds, 1–86,400,000 (24 hours). If omitted or null, the default for the style and kind. **0 means a persistent banner**, and is 400 if cursor is included. It applies to the whole request, so for a persistent banner together with a timed cursor toast, send two requests and give each its own time |
| `icon` | | `nudge` (the default bell, the only icon built into the app) or the name of a user icon in the icon folder (see "User icons" above). Case-insensitive. A user icon is available only once a PNG of that name (`<name>.png`) is in the icon folder. An unknown name (including a deleted user icon or a value that breaks the naming rule) is not rejected: it is shown as `nudge` and a `warning` is added to the response. A non-string is 400. Shown on banners and cursor toasts in the app icon style, and attached to system notifications |
| `url` | | http/https only. Other values are silently ignored |
| `key` | | Notifications with the same key are merged: the content changes in place to the latest one and the "×N" count goes up |
| `source` | | The name of the sender. Shown as "From" on a banner card, and in the recent notifications menu |
| `ref` | | A short reference to show on the banner (as "Ref") or cursor toast. Up to 32 characters |
| `order` | | `fifo` \| `lifo`. Changes, for this notification only, the order among those of the same priority in the feed. The default is fifo for `action` and `failure`, lifo for `done` and `info`. Any other value is 400 |
| `group` | | Burst grouping key (up to 64 characters). If given, grouping uses this instead of `source` and `host` |
| `host` | | Name of the sending machine (up to 64 characters). If omitted, this Mac. It is part of the group key and is shown as "On" on a banner card (not for `local`) |
| `buttons` | | If present, this is a question. A preset `ok` \| `okCancel` \| `yesNo` \| `yesNoCancel` (button ids are `ok`, `cancel`, `yes`, `no`), or an array of 1–4 `{"id","label","role"}` objects. `id` is up to 32 characters and `label` up to 24, and duplicate ids are 400. `role` is `default` \| `cancel` \| `destructive` (omit for an ordinary button). A question defaults to `action` if `kind` is omitted, and to banner if the style is omitted |
| `expiresInMs` | | Expiry of a question (integer milliseconds). Default 86,400,000 (24 hours), range 1,000–604,800,000 (7 days). Using it without `buttons` is 400 |
| `wait` | | How long to wait for a question's answer (integer seconds, 0–55). If greater than 0, the response is held for up to that long, and if an answer arrives meanwhile it is returned at once, with `"state":"answered"` and `answer`; otherwise the response has `"state":"open"`. It has no effect on ordinary notifications |

Giving a question `durationMs`, or sending it with `style: "cursor"` or a `styles` containing only cursor, is 400. `styles: ["banner","cursor"]` is accepted (the cursor side is an ordinary toast that just catches the eye). With `system` included, it is accepted even without a banner (it is answered with the notification's buttons).

Response to an existing `style` request, or when the style is omitted (always JSON):

```json
{"ok":true,"id":"…","status":"shown","style":"banner","count":1,"pending":0}
```

A `styles` request returns the outcome for each style in a `results` array, even if it has only one element:

```json
{
  "ok": true,
  "results": [
    {"ok":true,"id":"…","status":"shown","style":"banner","count":1,"pending":0},
    {"ok":true,"id":"…","status":"shown","style":"cursor","count":1,"pending":0}
  ]
}
```

After all fields are validated, the request is queued once for each chosen style. The cursor toast may appear immediately while the banner is still waiting, so check each of the `results`. A request is recorded only once in the recent notifications. During Do Not Disturb, all chosen styles respond with `suppressed`, except the banner and system notification of a question, which are still shown.

If the request was accepted but there is a problem worth reporting, a `warning` string is added at the top level of the response. Existing fields are unchanged, and even for a `styles` request there is just one at the top, not in the `results` elements. It is added for an unknown `icon` and when `system` could not be sent and was replaced (no bundle, permission off). If both, they are joined with `; `. For an unknown icon the text is `unknown icon '<name>', used 'nudge'`.

`status` is one of `shown` (displayed at once), `queued` (waiting in line), `merged` (merged into the same key or a group card) or `suppressed` (Do Not Disturb). For a banner, `shown` means it is immediately fully visible in an expanded place in the top area or at the front of the feed, and `queued` means it is waiting behind in the feed or in the collapsed row of the top area. `pending` is the number of cards not fully visible for a banner, and the number waiting in the queue for a cursor toast.

The response (and each `results` element) carries `placement`.

| `placement` | Meaning |
| --- | --- |
| `decide` | Banner top area (questions, persistent banners) |
| `feed` | Banner feed pile |
| `group` | Folded into a burst group card (from the third banner of a burst onwards) |
| `missed` | Not shown because of Do Not Disturb, collected in Missed (`action` and `failure` banners) |
| `cursor` | Cursor toast |
| `system` | Sent to macOS Notification Centre |

`done` and `info` banners, cursor toasts and system notifications not shown because of Do Not Disturb have no `placement`.

```json
{"ok":true,"id":"…","status":"shown","style":"banner","count":1,"pending":0,"placement":"feed"}
```

The response to a question also carries `state` (existing fields are unchanged). `id` is the question id, and for a `styles` request `id` is put at the top level too. If an answer arrives during `wait`, `answer` is added.

| `state` | Meaning |
| --- | --- |
| `open` | Waiting for an answer |
| `answered` | A person pressed a button. `answer` has `button` (id), `label` and `at` (ISO 8601, UTC) |
| `expired` | Expired |
| `withdrawn` | The sender withdrew it with `DELETE` |

```json
{"ok":true,"id":"…","status":"shown","style":"banner","count":1,"pending":0,"placement":"decide","state":"answered","answer":{"button":"yes","label":"Yes","at":"2026-12-23T07:43:49.120Z"}}
```

The response to `GET` and `DELETE /notify/<id>` is `{"ok":true,"id":"…","state":"…","answer":{…}}` (`answer` only when answered). An unknown id, or one that finished more than 10 minutes ago, is 404.

On failure it returns `{"ok":false,"error":"…"}` with 400 (validation failure, truncated request), 403 (Host mismatch), 404, 405, 408 (not all received within 10 seconds), 411, 413 (over 64KB), 415 (not JSON), 429 (open question limit), 431 or 501 (chunked).

Default display times: banner `action` 30 seconds, `failure` 20 seconds, `done`/`info` 10 seconds. Cursor toasts are 4 seconds whatever the kind. A positive `durationMs` applies the same time to the banner and cursor toast (macOS decides how long a system notification stays). Timing starts when it actually begins to be displayed from the queue, and an update with the same `key` restarts it with the new request's time.

A banner starts being timed when it stands at the front of the feed, fully visible. If you hover over the feed or the user is away, the remaining time is preserved and counting resumes later. A `durationMs: 0` banner stands in the top area and stays until closed with Close, by opening the link or by swiping it away. The feed and cursor queue keep going even while a persistent banner is up. It is not restored after the app quits or restarts. The cursor toast lets clicks through, so it does not support persistence. Timers accept millisecond settings, but the actual moments of display and fade completion vary with screen refresh and system scheduling.

## Start automatically at login (LaunchAgent)

`Support/uk.dokalab.nudge.plist` is a template containing placeholders (`__EXECUTABLE_PATH__`, `__HOME__`). launchd does not expand `~`, so replace them with absolute paths when installing. Check the paths before you install it.

The LaunchAgent launches the executable inside Nudge.app (because of system notifications). `ProgramArguments` is just `/path/to/nudge/build/Nudge.app/Contents/MacOS/Nudge`. The label is still `uk.dokalab.nudge`, so relaunching from the settings window (`launchctl kickstart -k`) works as before. To run the unbundled executable instead, change `EXEC` to `.build/release/Nudge`.

Install:

```sh
cd /path/to/nudge
scripts/bundle.sh

EXEC="$(pwd)/build/Nudge.app/Contents/MacOS/Nudge"
PLIST=~/Library/LaunchAgents/uk.dokalab.nudge.plist
mkdir -p ~/Library/LaunchAgents ~/Library/Logs
sed -e "s|__EXECUTABLE_PATH__|$EXEC|" -e "s|__HOME__|$HOME|g" \
  Support/uk.dokalab.nudge.plist > "$PLIST"
plutil -lint "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
```

Status and logs:

```sh
launchctl print "gui/$(id -u)/uk.dokalab.nudge" | head -30
tail -f ~/Library/Logs/Nudge.log
```

Switching to the new executable after rebuilding:

```sh
scripts/bundle.sh
launchctl kickstart -k "gui/$(id -u)/uk.dokalab.nudge"
```

When moving a LaunchAgent installed with the unbundled executable (`.build/release/Nudge`) over to the app, do not repeat "Install" above. The template (`Support/uk.dokalab.nudge.plist`) puts `NUDGE_PORT=47817` in `EnvironmentVariables`; if the installed plist deliberately removed this value, reinstalling would lock the port field and stop the port saved in the settings window from taking effect. Back up the installed plist and change only `ProgramArguments`. Check the app first, then take the agent down:

```sh
cd /path/to/nudge
scripts/bundle.sh

APP="$(pwd)/build/Nudge.app"
EXEC="$APP/Contents/MacOS/Nudge"
PLIST=~/Library/LaunchAgents/uk.dokalab.nudge.plist
BACKUP="$PLIST.bak-$(date +%Y%m%d%H%M%S)"

# 1) First check that the app exists and its signature is valid. If this fails, stop here (the running Nudge is left alone).
test -x "$EXEC" && codesign --verify --strict --deep "$APP" && echo OK

# 2) Back up and change only the executable path (EnvironmentVariables and the other entries stay as they are).
cp "$PLIST" "$BACKUP"
/usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $EXEC" "$PLIST"
plutil -lint "$PLIST"

# 3) Take it down and bring it back up.
launchctl bootout "gui/$(id -u)/uk.dokalab.nudge"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
sleep 2
curl -sS http://127.0.0.1:47817/health
```

If `/health` does not answer or `bootstrap` fails, roll back to the backup:

```sh
launchctl bootout "gui/$(id -u)/uk.dokalab.nudge" 2>/dev/null
cp "$BACKUP" "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
tail -50 ~/Library/Logs/Nudge.log
```

Uninstall:

```sh
launchctl bootout "gui/$(id -u)/uk.dokalab.nudge"
rm ~/Library/LaunchAgents/uk.dokalab.nudge.plist
```

`KeepAlive` is `SuccessfulExit = false`, so it is relaunched only after an abnormal exit. If you quit it with "Quit Nudge" in the menu, it stays off until the next login.

## Port

The default is `47817`. Change it in the settings window or with the `NUDGE_PORT` environment variable (the environment variable wins; it accepts 1–65535, and an invalid value means the default). When launching via the LaunchAgent, change it in the plist's `EnvironmentVariables`. If the port is already in use, the menu bar icon gains a dot at its bottom right and the status line at the top of the menu shows the error.

## Security

- **Bound to 127.0.0.1 only.** The listener's local address is fixed to `127.0.0.1` (`requiredLocalEndpoint`), `acceptLocalOnly` is on, and an incoming connection whose remote address is not loopback is dropped at once. Other devices on the same network cannot reach it.
- **Host header check.** Anything other than `127.0.0.1`, `localhost` or `[::1]` is 403. This blocks the route by which a browser gets in through DNS rebinding.
- **`Content-Type: application/json` required.** A browser has to make a preflight request (CORS preflight) to send this header to another origin, and this server does not allow CORS, so a web page cannot put up notifications behind your back.
- There is no authentication. Any process running on the same Mac can send notifications.
- Only http/https `url` values are opened. Values such as `file:` and `javascript:` are discarded.
- An answer to a question comes only from a person pressing a button on this Mac. Over HTTP you can only read and withdraw questions, not answer them.
- Body 64KB, headers 16KB, read deadline 10 seconds. One request per connection (`Connection: close`).

## Structure

```
Package.swift
Sources/NotifierCore/          pure logic (no AppKit), covered by tests
  NotifyModels.swift          kind, style, request model, icon and colour names per kind
  NotifyRequestParser.swift   request JSON validation
  IconCatalogue.swift         icon naming rules, resolving the icon value (unknown gives nudge and a warning)
  UserIconStyle.swift         reading and writing user icon sidecars (how they are drawn)
  DisplayRouting.swift        choosing the display style from the kind, auto-dismiss times
  DisplayLifetime.swift       elapsed time and hover pause calculation
  NotificationScheduler.swift cursor queue (stacking up to 4), merging on the same key
  BannerBoard.swift           banner area state machine (top area, feed order and time, user away, missed, burst grouping)
  BannerAreaLayout.swift      banner area layout calculation (cards, strips behind, pills)
  CardContent.swift           what a banner card says (named values, time left, outcome, buttons), fitting the named values to the width
  BannerDisplay.swift         Display setting values and choosing the screen
  TimeRing.swift              time ring calculation (cursor toast remaining proportion, whether to shrink continuously or in steps)
  AnnouncementThrottle.swift  one VoiceOver announcement every 2 seconds
  Questions.swift             question model, button presets, question ledger (state machine, 10-minute retention, limits), QuestionCentre shared by multiple threads (long-poll)
  RecentList.swift            10 recent notifications, requests kept for showing again, question results
  SnoozeBook.swift            delayed reminder scheduling calculation (no control in the app uses it at present)
  HTTPMessage.swift           minimal HTTP/1.1 parser and JSON responses
  Router.swift                path, method, Host and Content-Type checks
  PanelGeometry.swift         position calculation for banners and cursor toasts
  AppConfig.swift             port environment variable, capabilities, shape of the /notify response
  NotificationPermissionGuide.swift permission status text, button and guide card timing
  SystemNotifications.swift   system notification rules (falling back to banner without a bundle, kind mapping, grouping, identifiers, question categories), rules for moving the old settings domain
  NotificationTest.swift      the cases of "Try it" in the settings window
  Settings.swift              settings storage format, precedence of environment variable > saved value > default
Sources/Nudge/    AppKit app
  NudgeApp.swift  entry point (.accessory)
  AppDelegate.swift           wiring of server, menu and coordinator, relaunch
  AppDefaults.swift           whether running as an app bundle, opening the settings domain, moving values from the old Nudge domain
  SystemNotifier.swift        sending via UNUserNotificationCenter, permission, question button actions, icon thumbnails
  PermissionGuideController.swift permission guide card
  HTTPServer.swift            Network.framework NWListener
  NotificationCoordinator.swift banner area, cursor queue, recents, Do Not Disturb, accessibility announcements
  BannerAreaController.swift  chooses the screens for the banner area, mouse over the feed across them
  BannerAreaRenderer.swift    banner area panels on one screen (cards, strips behind, N more, Missed pill)
  BannerView.swift            banner card (Compact and Split layouts, swiping, hovering, clicks)
  CardParts.swift             parts of the card (named values, time left, the strip of Split)
  BannerButtons.swift         card buttons (capsules for Compact, cells for Split)
  TimeRingView.swift          circular countdown for banner cards and cursor toasts
  PresenceMonitor.swift       user away (30 seconds without input, screen lock, sleep)
  CursorToastController.swift
  StatusMenuController.swift  menu bar
  SettingsStore.swift         settings store (suite uk.dokalab.nudge), applying glass clarity at start-up
  SettingsWindow.swift        settings window (SwiftUI), "Try it" and its preview (a real notification panel shown as a child window)
  IconSettingsView.swift      settings window Icons tab, add icon sheet
  IconLibrary.swift           reading and watching the user icon folder, converting pictures to PNG and saving, reading and writing sidecars
  UIComponents.swift          floating panel, glass background, capsule button
  Log.swift
Tests/NotifierCoreTests/
Support/
  uk.dokalab.nudge.plist      LaunchAgent template
  AppIcon.icns                app icon copied into Nudge.app
  AppIcon-source.png          source picture of the app icon
  AppIcon-1024.png            1024px app icon picture, also used as the sample user icon by verify-notify.mjs
scripts/
  bundle.sh                   builds build/Nudge.app (universal release build, bundle, signing)
  make-dmg.sh                 packs build/Nudge.app into a disk image
  verify-notify.mjs           checks a release build with real windows and HTTP
  make-icon.swift             draws AppIcon.icns (purple tile and white bell)
  import-icon.swift           makes AppIcon.icns from a picture file
```

## License

Copyright (C) 2026 DokaLab. Nudge is free software, licensed under the GNU General Public License, version 3 only (GPL-3.0-only). See [LICENSE](LICENSE).
