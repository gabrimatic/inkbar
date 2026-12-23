# Inkbar specification

Single source of truth. README.md and docs/PLATFORM.md describe what ships; this file states what must be true. If they disagree, fix them to match this file.

## Product

A Liquid Glass action bar that appears when text is selected in any Mac app. Free, on-device, never takes focus from the app being typed in, never logs or stores selected text.

## Platform and quality bar

- macOS 26 or later on Apple silicon, designed for the macOS 26 and 27 Liquid Glass language. Swift 6, bundle id `info.gabrimatic.inkbar`, built with `build.sh` (`INKBAR_SIGN_IDENTITY` names a keychain signing identity, `-` forces ad hoc).
- Windows, permissions, menus, login item, launch and icon code live in Sources/Kit, the same files in every app of this family.
- IBM Plex Sans (bundled, SIL Open Font License, full text in Resources/Fonts/OFL.txt) on every surface the app draws itself, the system font on native controls, SF Symbols for in-app line icons. Ink, ice and accent only (docs/DESIGN.md). Card, bar and rows share one radius scale. Motion is SwiftUI animation at the display's refresh rate.
- Light and dark both correct. Glass never stacks on glass.
- Reduce Motion, Low Power Mode and a hot Mac: a short fade instead of a spring. Reduce Transparency: solid surfaces. Increase Contrast: visible border. VoiceOver: label and hint on every control, and an announcement of the actions, their numbers and the note when the bar appears.
- Idle CPU near 0%, nothing polls. At rest the app stays under 15 MB physical footprint before its first bar, and under 40 MB after.
- Secure by default: input is untrusted, every failure path fails closed, every link is encoded and https (or mailto, tel, dict), no logging of selected text, no network use by Inkbar itself.
- Decisions on what is not adopted live in docs/PLATFORM.md.

## When the bar appears

1. After a selection by mouse (drag, double-click, triple-click, Shift-click) or by Shift plus the keys that move a selection. A keyboard selection shows once the keys rest for 0.35 s.
2. A mouse selection gets its bar even when the app publishes it late: an empty read is repeated (up to five reads over about 1.1 s), and an Accessibility selection notification shows the bar at once. The selection is read from the app whose window the button went down on (the frontmost app when that cannot be told or is Inkbar itself). An app that comes forward just after the release is read as the app of that selection. An app that times out is retried like one that has not published yet. An app that was still starting is asked again for its notifications.
3. Only for a selection that this gesture made. Text can still be selected from earlier while the mouse moves or resizes a window, or drags a slider, a scroll bar, a splitter or a canvas. None of these bring up the bar.
4. Not for typing. A capital letter that completes itself, and Shift-Tab into a field, select text nobody chose.
5. Not for Command-A or app-driven selections (Find). The bar on demand covers those.
6. On demand: "Show Bar for Selection" in the menu bar menu, and a shortcut the user records in Settings > Bar (none by default; pressing it again closes the bar). It follows every safety rule below. When there is nothing to show, a short line at the pointer says why.
7. Trigger mode: after every selection, or only while Option, Command or Control is held.
8. Per-app rules: "Only with the key held" (default for Terminal, Warp, iTerm2, Ghostty) and "Never" (default for Keychain Access, Passwords, 1Password, Bitwarden).
9. Paused (menu, Settings, Control Center control, Shortcuts) or paused by a Focus filter: never shows, on demand included. Focus pause never changes the user's own Pause switch.
10. No bar without access to every app. Granting it starts Inkbar at once, and taking it away stops it.

## Secure fields: fail closed

11. Never shows for password fields or while secure input is on.
12. The clipboard fallback (apps that hide text from Accessibility) runs only after a mouse selection or on demand, only when secure input is off and the selection's app is the frontmost one (Command-C goes there). After a mouse selection both the focused element and the element under the drag must be readable, neither a password field, one positively text, and no list row, table, toolbar or control between the element under the drag and the page or text view. On demand the focused element must be positively text. Never from buttons, window chrome, file lists or Finder. Switchable off in Settings.
13. The user's clipboard is never lost. What was on it goes back with every item and type, in every case below; what anyone else writes meanwhile wins and stays:
    - An app that answers Command-C late, up to 3 s after the bar gave up on it, is still undone, unless the user pressed a key or clicked since.
    - Two borrowings that overlap give back what the user had, never what Inkbar put there in between.
    - Quitting gives it back at once.
    - Files an app has only promised cannot be given back, so then nothing is borrowed.
    - Where macOS asks before an app may look at the clipboard ("Paste from Other Apps"), Inkbar does not look on its own. The fallback is off there, and Settings > Apps says so.
14. If anything cannot be read, no bar.

## Placement

15. Just above the selection, below it when there is no room above. Never under the menu bar, the Dock or the camera notch, never off a screen. On the screen that holds the selection. Joins all Spaces and full-screen apps.
16. Centered on a selection narrower than the bar. Over a wider one the bar stays over the selection, as close to the pointer as it can. A selection is cut to the part inside its window. One taller than 240 points is pointed at where the user is: the pointer after a mouse selection, the end that is on screen after a keyboard one. An app that reports a place outside its own window is not believed, and the pointer decides.
17. Everything grows from the edge that faces the selection, inside one clear panel that lets clicks through where nothing is drawn. The row of buttons never moves for a note, a hint or a late button: late buttons come in at the end, whatever the user's order, and the row shifts only when it would leave the screen.
18. A card opens on the bar's side, or on the other side when only that one has the room, centered on the bar and kept on screen.

## Leaving

19. Typing, scrolling, a click elsewhere, switching apps, the app quitting, a Space or display change, sleep, locking the screen and switching users close it. It always fades. Momentum left from an earlier fling and fingers resting on the trackpad do not close it.
20. A triple-click does not pop two bars: the double-click's bar stays while the third click lands, and the line's bar replaces it in place. A triple-click that reads nothing takes it down. The bar points at the selected text, not at the highlight of the line break a triple-click adds, and a line break at the ends of a selection never makes Clean Copy appear.

## Keys

21. While the bar is up `1` to `9` run its actions in order. In a card:
    - `1` to `9` pick a row, and the up and down arrows move the highlight.
    - Return presses the main button or the highlighted row.
    - Command-C copies the card's answer instead of the selection.
    - The left arrow goes one step back: from an answer to the list it was picked from, from a card to the bar.
22. `Esc` closes the bar and every card, also while an answer is still being written. Command-Option-Escape stays macOS's.
23. No key the bar takes reaches the document, in any part: its repeats while it is held and its release are taken too, also after the bar has gone. A held number runs one action, once. With number keys on, a digit with nothing behind it is taken as well, so it never replaces the selection.
24. The keyboard event tap and the scroll watcher run only while the bar is visible, or until a key it took is released. The tap runs on its own thread and decides from a snapshot of the bar, so a busy main thread never lets a key through. A key that closes the bar closes it for the keys right behind it. A tap the system switches off is switched on again at once. If the tap is refused or cannot be kept on, typing still closes the bar, and every key hint goes away with its key.
25. Number keys are switchable. Buttons and rows show the key that presses them.

## Actions (shown only when they fit)

| Action | Shown when |
| --- | --- |
| Open Link | one web link; opened over https, tracking parameters removed |
| New Email | one email address; opens a draft, sends nothing |
| Call | a phone number (5 to 15 digits) |
| Show in Maps | a street address, or the on-device model reads the selection as a place |
| Calculate | a sum such as `12 * (3 + 4.5) / 2`, `2^10`, `200 * 15%`, with functions such as `sqrt` and `round`, `pi` and `e`; lone numbers, dates and IDs are refused |
| Convert | one amount with a unit (length, weight, volume, temperature, speed, area, pressure, energy, fuel), such as `5 miles`, `72 °F`, `5'11"` or `1 1/2 cups`, between metric and imperial; or a time with a zone that is not this Mac's, such as `3pm PST`, into local time. Lookalikes such as `12 pt`, `5G` and `1st` are refused |
| Copy | always |
| Search | up to 2,000 characters, not a link or email address; Google, DuckDuckGo, Kagi or Perplexity |
| Translate | up to 5,000 characters whose language is clear and one Apple Translation has, not a link, an email address or an amount; on-device Apple Translation, both ways (rule 29) |
| Apple Intelligence | text with letters, model available and language supported: Summarize (25 words or more), Explain, Rewrite (three or more words; three versions at once), Proofread (three or more words; marks the changed words, says so when nothing needs fixing), Reply (three or more words in text that cannot be edited; yes, no, a question); on-device, streamed; one fitting task runs at once, several open a list; a selection too long for a task says how much to select; the selection is treated as material, never as instructions; answers in the text's language when that is clear, else Explain and Reply use the Mac's language |
| Look Up | one to three words of letters, up to 40 characters, in Dictionary |
| Paste Clean | field editable and clipboard holds text (not a file); pastes plain, tidy text with clean links |
| Clean Copy | cleaning would change the text; copies it cleaned |
| Change Case | text with cased letters: UPPERCASE, lowercase, Title Case (acronyms stay when the text also has lowercase) |
| Count | two or more words, or 20 characters: words, characters, lines |
| Letterboxd, IMDb | the on-device model reads the selection as a film or series, or it ends in a year in brackets |
| Shop, Amazon | the on-device model reads it as a product; Amazon opens the store of the Mac's region |
| Wikipedia | the on-device model reads it as a person or company |
| Goodreads | the on-device model reads it as a book |
| Apple Music | the on-device model reads it as music |
| Add to Calendar | read ahead finds an event and the system date detector finds its date; a card shows the draft, Add hands an .ics file to Calendar, which asks first |
| Add Contact | read ahead finds a contact and the detector finds an email or phone; a card shows the draft, Add hands a vCard to Contacts, which asks first |
| Add to Reminders | read ahead finds work to do; a card lists one task per action (at most eight), Add saves them to the default list through EventKit, all or none, with due dates from the date detector |
| Ready Replies | read ahead finds a message in text that cannot be edited; three replies are written before the card opens |

26. Default order: Open Link, New Email, Call, Show in Maps, Calculate, Convert, Copy, Search, Translate, Apple Intelligence, Look Up, Paste Clean, Clean Copy, Change Case, Count, then the actions read ahead adds. An action new in a version joins a user's own order after the one it follows by default.
27. A sum or an amount has its answer at once, in a note beside the bar. A click copies it. Its card adds Replace.
28. Cleaning removes `utm_*`, `fbclid`, `gclid`, `msclkid`, `si`, `igsh` and other tracking parameters; odd spaces become plain; zero-width characters are dropped (keeping the joiners emoji and Persian need); runs of spaces collapse; line ends are trimmed; at most one blank line stays; indentation is kept.
29. Translate goes into the target language (the Mac's first by default). Text already in it goes into a second language: the Mac's next one by default, any other, or none. The card's title is a menu that switches to any language Apple Translation has. A pair that needs a download offers it, and the app with the text gets the keyboard back after macOS's prompt. A pair that is not supported says so.

## Read ahead

30. Runs after the bar shows and never holds it up, with Apple Intelligence available.
31. First the on-device model reads what a short selection names (one line, up to six words and 60 characters), when a topic action is on. It only picks a topic from a fixed list: Inkbar owns every button and link.
32. Then, when no topic was found and Read ahead is on in Settings > Language & Search, one sort on the on-device model, held to what the text can really be, and one focused pass. The selection is up to 2,000 characters in a language the model supports; anything else stays silent. Everyday text gets nothing.
33. Errors, long passages (20 words or more) and technical or foreign terms (four words or fewer) get a note beside the bar, on its own glass. A click copies it. It sits on the far side of the bar, or across the selection when there is no room there.

## Cards

34. Every card has the way back, its title, a close button, and one main button in accent. Copy takes exactly what the card shows. Replace shows when the field is editable: Translate, Calculate, Convert and Proofread. Rewrite, Reply and Change Case are rows: a row replaces the selection when the field is editable and copies otherwise.
35. Lists in cards share one icon column, title column and number badges, and one highlight for the pointer and the keys. Languages are named without their region ("German → English"). Text that reads from right to left sits on the right.
36. A card that ends in a dead end has a button or a menu forward: another language, a download, System Settings.
37. The bar turns into the card: one surface that changes its size, with its content fading over. An answer that is being written grows the card with it. A result taller than its card scrolls and fades at the cut edge. The second half of a double-click never presses anything.
38. The hover hint names the button and its number, 8 points clear of the bar. It is flat: the ground and a hairline. One highlight slides between the buttons.
39. Action glyphs share one regular weight: outline SF Symbols only, and IMDb as its name in IBM Plex Sans, as tall as the symbols' capitals.
40. Replace and Paste Clean write through Accessibility, and by pasting where the app refuses or does nothing. The spaces and line breaks at the ends of the selection stay. If the app has moved its selection, the old one is selected again first. When the text cannot go where it belongs, nothing is changed there, the text goes on the clipboard, and the bar says so.
41. Something that ends after its card has gone, such as tasks added after macOS asked about Reminders, is said in a short line where the bar was.
42. One entrance on appear, no ambient motion. Force Touch haptics: an alignment tap on appear, a generic tap on action; switchable.

## Settings

43. The window opens on the pane it was left on and remembers its place:
    - **Bar:** a live drawing, when the bar shows, the key to hold, the shortcut, number keys, trackpad taps.
    - **Actions:** the bar as the user has set it over six samples, drawn by the bar's own view and planned by its own rules; under it one list to drag into order and switch on or off, with moves in each row's context menu; Restore Defaults. Pointing at a row lights its button in the picture.
    - **Language & Search:** both translation languages, Apple Intelligence's state, Read ahead, the search engine.
    - **Apps:** rules for installed apps, Add App… (starts as "Never"), remove a rule, and the clipboard fallback. Rules for apps that are not installed stay saved but are hidden.
    - **General:** Pause, Launch at login, menu bar icon.
    - **Permissions:** rule 45, a privacy line, and Show Again for the welcome window.
    - **About:** version, tagline, links and a "Using Inkbar" section with the keys.
44. Every setting is explained by its label or a line under it. Stored in UserDefaults only.

## A Mac app

45. Each permission is one row, the same in the welcome window and in Settings, named as this macOS names it, with one button and a live state:
    - Allow… clears Inkbar's own old entry, asks macOS, and opens the right list in System Settings when macOS shows no prompt.
    - While it waits, the row lists what to press there, and the window stays in view beside System Settings.
    - Allowed appears by itself, and Inkbar's window comes back to the front. A refusal, or closing System Settings, brings Allow… back.
    - On macOS 27.3 and later only access to every app counts. Access to chosen apps shows as not enough, with the way to widen it.
46. Reminders is asked for the first time the user presses Add on a task card, never before. A refusal shows a card with the way to System Settings, and Settings > Actions shows it too.
47. The welcome window shows a live drawing, the permission and the Launch at login switch. Its button, Esc and the close button end it the same way, and it never returns on its own. A later launch with the permission missing opens Settings > Permissions.
48. Launch at login starts on. It is registered when the welcome window closes, never before. The welcome window and Settings show the real state, and say so when it was switched off in System Settings.
49. While one of its windows is open, Inkbar is a regular app: Dock icon, menu bar, Command-Tab, and the window comes to the front with the keyboard. When the last window closes it goes back to the menu bar alone. The bar itself never makes it one.
50. The menu bar menu opens with the app's name and its state, then Finish Setup… when the permission is missing, Show Bar for Selection, Pause Inkbar, Settings… (Command-comma), About Inkbar and Quit Inkbar (Command-Q). The icon is optional: every function stays reachable through Settings.
51. A second launch, or opening the app from Finder, Spotlight or its Dock icon, brings back the window that is open, else the welcome window until it is finished, and Settings after that. SIGTERM is a normal quit.
52. Opened from a disk image, Downloads or the Desktop, Inkbar offers to move itself to Applications first.
53. App Intents: Show Inkbar for Selection, Toggle Inkbar, Pause or Resume Inkbar, Clean Text, Calculate, Translate Text on Device, Write with Apple Intelligence, with App Shortcuts, Siri phrases and Spotlight entries. A Focus filter pauses Inkbar. A Control Center control on macOS 27 runs its action only inside the app (`allowedExecutionTargets = .main`).
54. Logs under subsystem `info.gabrimatic.inkbar`, never containing selected text. Info level states why a selection did or did not show a bar.
55. Releases are signed with the project's own certificate, the same one every time, so an update keeps its permission. install.sh and scripts/package.sh check for it. Release files: `Inkbar-<version>.zip`, `Inkbar-<version>.dmg` and `SHA256SUMS.txt`. `install.sh` options: `--no-open`, `INKBAR_VERSION`, `INKBAR_INSTALL_DIR`, `INKBAR_BASE_URL`; it falls back to `~/Applications` when `/Applications` is not writable.

## What 1.1 added, and why

- **Convert, and answers at once.** An amount in the wrong units is one of the things people select text for most, and it needed a web search. Foundation has the units and the system date detector knows the zones, so it is instant and on the Mac.
- **Translate both ways.** Someone who lives in two languages selects text in both, and the bar only worked for one of them.
- **The bar on demand.** Command-A and Find select text without a gesture, and the Shortcuts action that covered it does not run in an app without a developer team's signature.
- **Keys in cards.** Return used to go through to the document and replace the selection while a card was open. Now it does what the card's main button does.

## Known limits

Apps that neither expose text nor answer Command-C get no bar. Translation covers the languages Apple Translation supports. Plain http links open over https only. macOS 27.3 runs App Intents, the Focus filter and the control only for apps signed by a developer team.

## Design language

docs/DESIGN.md is binding for every surface, icon and word in this app.
