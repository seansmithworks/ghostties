# Changelog

All notable changes to Ghostties are documented here. Ghostties is a macOS terminal app built on top of [Ghostty](https://ghostty.org) that adds a multi-agent workspace sidebar.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Releases are plain 0.x.y versions until v1.0.0.

---

## [Unreleased]

### Added

- **A hand cursor over what you can Cmd-click.** Hold Cmd and point at a web link, folder or file in a thread terminal. The pointer turns into a hand when a Cmd-click would open it, including inside Claude Code.

### Changed

- **A plain click now goes to the terminal.** Cmd-click opens links and files in the thread's browser and takes you there. Clicking without Cmd never opens anything.
- **Shift+Cmd-click opens a web link in your default browser everywhere,** not only inside full-screen programs.

---

## [0.6.2] — 2026-12-27

Click a link or a file path in a thread and it opens in that thread's browser. This release also stops Ghostties from switching off your Codex hooks, and fixes ways it could lose saved threads or split panes.

### Added

- **Move between the terminal and its browser from the keyboard.** With a thread's browser beside the terminal, ⌥⌘→ moves to the browser and ⌥⌘← comes back. A split pane in that direction still comes first. The View menu has the same two moves as Focus Browser and Focus Terminal.

### Changed

- **Links, files and images open in the thread's browser like a browser would.** In a thread terminal, click a web link, a folder, or a file the browser can show (web page, image, PDF or text) to open it beside the terminal and go there; Cmd-click opens it in a background tab. Paths work as Claude Code prints them (`docs/foo/index.html`, `build_sn.py:561`), including in its full-screen view. For what the browser won't show, such as archives, hidden files, and files sitting directly in your home folder, Desktop, Documents, Downloads or Library, a plain click goes to the terminal as before, and Cmd-click on a path (`./build.zip`) does what any terminal does: it opens the file in its Mac app. Scripts, apps, installers, Finder aliases and location files are never launched from a click: they show in the browser or are refused. Inside a full-screen program such as Claude Code, Shift+Cmd-click on a web link now opens it in your default browser. Other Shift, Option and Control clicks, drags, split panes, and terminals outside a thread work as before.
- **Closing a window ends all of its threads, and asks first if any of them is busy.** It only checked the terminal on screen, and other threads could keep running out of sight. Undo the close in time and they all come back, still running. Close All Windows asks too.

### Fixed

- **Saved threads are no longer overwritten when they can't be read.** Ghostties took an unreadable file for a new install and saved an empty list over it. It now says so at launch and leaves the file untouched.
- **Splits stay with their thread.** A new split pane, and whatever ran in it, could disappear when you switched threads. Typing `exit` in a thread's last pane now ends the thread instead of leaving a blank canvas. Cmd+Z no longer brings one thread's panes into another, and moving a pane between windows can no longer be undone, because undoing it could destroy the pane.
- **Ghostties no longer switches off your Codex hooks.** It wrote its own Codex hook in a form Codex rejects, which turned off every Codex hook you had. It now writes it correctly, repairs its earlier entry at launch and leaves your other hooks alone. Codex may ask you to approve the repaired hook once more.
- **A second window can't delete or restart a thread that is running.** Stop now reaches the window that has it, and removing a project asks first when any of its threads is running.
- **Closing the browser never ends the thread beside it.** In the browser's last tab, Cmd+W closed the whole thread. It now asks "Close browser?" and closes only the browser, and typing goes back to the terminal. File > Close does the same; with the terminal in focus, both work as before.
- **A new terminal no longer hangs once the browser is open.** With a browser loaded, a new terminal could stay blank and never start.
- **Developer Tools no longer quits the app.** The wrench in the browser bar opens them in a window of their own; press it again, or close that window, to put them away.
- **Opening the browser for the first time no longer crashes the app on macOS 15 and later.** It could, while terminals were busy.
- **Closing a browser right after opening it no longer crashes the app.**
- **The browser starts cleanly after a crash.** Resetting it could leave the app stuck. A failed start also no longer counts as a crash, which reset the browser and signed you out of sites.
- **Cmd+V pastes a screenshot into Claude Code.** With only an image copied, pressing Cmd+V did nothing. It now hands the image to Claude, including in resumed threads and split panes, and so do Edit > Paste and a right-click paste.
- **Cut, copy, paste and undo work in the browser.** Cmd+X, Cmd+C, Cmd+V, Cmd+A and Cmd+Z did nothing in a page or the address bar. They now work there, and in the app's other text fields.
- **Busy task folders no longer stall sidebar updates.** Steady file changes could keep statuses from refreshing.
- **Two smaller fixes.** Switching to the next or previous thread no longer acts as if it moved when it couldn't, and VoiceOver no longer jumps to a composer that has already been replaced.

---

## [0.6.1] — 2026-12-09

The beta label is gone: releases are now plain version numbers. Threads that were open when Ghostties went away, whether you quit, an update restarted it or it crashed, come back on the next launch.

### Added

- **Threads reopen after an update, quit or crash.** Every thread that was open when Ghostties went away comes back on the next launch, resumed where it left off. A thread you closed yourself, or ended with `exit`, stays closed.

---

## [0.5.0-beta.29] — 2026-12-08

Threads that start other threads now nest under them in the sidebar, and `gt thread` launches a Claude thread from the command line. `gt browser open` works in the release app, for web pages, local files and whole folders, and opens beside the terminal that asked. Each thread has its own paired browser: the pane follows the thread you pick, Cmd+B and Cmd-click use it, and Cmd-W closes one tab at a time. Folded projects get a tile stack and a calmer fold motion, all the type is now SF, and Ghostties is merged up to upstream Ghostty's December 3 main.

### Added

- **Dispatcher folder in the sidebar.** A thread opened by another thread nests under the one that opened it, two levels at most, within the same project. A dispatcher folds and unfolds (it remembers), a long list shows "+N more" with "Show less", the selected thread always stays visible, and the guide line never crosses the selected card.
- **`gt thread` / `gt t "<brief>"` launches a Claude thread.** It opens a new Claude thread in the caller's project as a background tab under the thread that ran it, without taking focus. The brief is passed to Claude as plain text, so a brief that starts with a dash is safe. `--brief-file` is read by `gt` itself, and `--cwd` must be an existing folder in your home folder.
- **`gt browser open <url | file | folder>` in the release app.** From any Ghostties terminal it opens the page in a browser beside that terminal. A file or folder is served privately on this Mac only, its own folder included, so a page's stylesheet and scripts load. A folder opens its `index.html`, or a listing. Dotfiles are never served, even through a link. Your home folder, Desktop, Documents, Downloads, Library and `/` are refused as too broad: put the file in its own folder. Outside Ghostties, `gt` opens your default browser instead (`--no-fallback` makes that an error). `gt` now ships inside the app.
- **Shorter ways to open the browser.** `gt b seansmith.works` and `gt browser seansmith.works` both work: `open` is optional, and a bare domain gets `https://` (`localhost` and `127.0.0.1` get `http://`). A file that exists always wins over a domain-like name.
- **`browser` in the composer.** Type `browser seansmith.works` and press Return for a full-view browser, or `browser` alone for a blank one. It completes as you type, like repos and `theme`. In the list, ↓ and ↑ now move the grey suggestion with the highlight, so the suggestion always shows what Return runs. A leading `/` always means a command.
- **Paste screenshots into Claude Code with Cmd+V.** When the clipboard holds only an image, Cmd+V in a Claude Code session hands it to Claude, the same as Ctrl+V. Text pastes are unchanged.
- **Cmd-click a link to open it in the thread's browser.** A web link clicked in a Ghostties terminal opens in that thread's browser beside it, the same one `gt browser open` uses, instead of your default browser. Split panes, files, mail links and anything the browser can't open still go where they did before.

### Changed

- **Cmd+B shows the thread's own browser.** On a terminal thread, Cmd+B (and the globe button) shows that thread's paired browser, the same one `gt browser open` and Cmd-click use, and opens one the first time. Before, it created a separate browser session. Press again to hide it.
- **A focus ring marks the focused side.** With the browser and terminal side by side, the one with keyboard focus gets a thin ring. It shows only while the window is key, and not for a single pane or a full-view browser.
- **Fold motion and header layout.** Folding and unfolding projects fades with a short eased motion, and closing plays the opening in reverse. Reduce Motion keeps the instant toggle. Project headers get a count column and a chevron column on the right, and "3 need you" sits on a second line under the name, centred with the tile.
- **The browser pane follows the active thread.** A thread and the browser it opened are a pair: pick a thread and its browser shows beside it. A thread without a browser shows the terminal alone, and a browser from Cmd+T still fills the window. A `gt browser open` from a background thread opens its browser without taking over your view.
- **One SF type family.** The terminal defaults to SF Mono at 14 pt with a taller line and more padding, and the sidebar and composer use one SF size scale. Any `font-family` or other line in your config still wins.
- **Folded projects show their tiles.** The row for projects with no threads shows a stack of the first three project tiles, projects with real icons first, then a "+N" tile for the rest, instead of "No threads · N". In the collapsed sidebar it reads "+N".
- **Spacing and corner radii follow a scale.** Rows, chips and cards shift by a point or two, and a few corners change by 1 to 2 points.
- **Ghostties is merged up to upstream Ghostty's December 3 main**, including its renderer fix. Building from source now needs Zig 0.17.1.

### Fixed

- **Cmd-W closes the focused browser tab.** With the browser focused and several tabs open, Cmd-W closes that tab instead of the whole browser. On the last tab it closes the browser, with its confirmation as before. With the terminal focused it is unchanged.
- **Closing one thread no longer hides another thread's browser.**
- **Help text, first-run hints and empty states are readable.** They now clear 4.5:1 contrast in light and dark, and so do two terminal palette colors, bright black in Dark and white in Light.
- **The Settings preview no longer cuts off its bottom row.** The preview strip in Settings and Appearance is tall enough for every Icons and Text option, and changing an option no longer moves the controls below it.
- **The rail's count badge is round again**, and a single thread reads "1 needs you".

---

## [0.5.0-beta.28] — 2026-11-19

Settings is now one window for everything, with a search field and a live preview. The sidebar follows the thread you pick, shows each thread on one line, and folds projects that have no threads into one row. The embedded browser gets real tabs, a cleaner tab strip and its own Cmd+T, Cmd+L and Cmd+R. This beta also fixes a freeze that could hang the whole app after the display slept or changed.

### Added

- **One Settings window.** Cmd+, opens a single window with a searchable list down the side: General, Appearance and Sidebar for the app, each of your projects plus Templates, and MCP Sources for agents. Appearance, Sidebar and project panes show a live preview strip, so you see a change before you leave the pane.
- **Sidebar row settings.** Settings → Sidebar has Icons (None, Small or Large) and Text (Standard or Detailed). Large and Standard match how the sidebar looked before; Detailed shows every row's second line.
- **Browser shortcuts.** While the browser has keyboard focus, Cmd+T opens a new browser tab, Cmd+L selects the address field, Cmd+R reloads, and Cmd+[ and Cmd+] go back and forward. Everywhere else those keys do what they did before.
- **Quick create from a project header.** Hover a project header and a + replaces its count. Click it to open the composer with that project filled in, or Option-click to start a thread right away.

### Changed

- **Projects with no threads fold into one row.** Unpinned projects with no threads collect in a "No threads · N" row at the bottom of the sidebar. A project with any thread stays listed, pinned projects never fold, and nothing moves while the pointer is in the list.
- **Thread rows are one line.** A second line appears only when a thread needs you or hit an error. VoiceOver still reads every row's status.
- **The sidebar follows your selection.** Switching to a thread scrolls the sidebar to it, clear of the bottom tray.
- **The sidebar closes and reopens on a spring**, and toggling it again mid-animation carries on smoothly instead of jumping.
- **A clean browser tab strip.** Tabs are one line with long titles cut off, equal width, with a close button on hover and on the selected tab. The strip stays the same height and shows even with one tab, so + is always there.
- **Browsers you make on purpose fill the window.** A browser from the composer, Option-click or the tray takes the whole canvas. Cmd+B and `gt browser open` still open it beside the terminal.
- **The composer sits still.** Its field stays a third of the way down the window, the ghost is larger and flips now and then, and in short windows it lies on its side. Reduce Motion turns the movement off.
- **More project icons are found**, including Next.js `src/app` icons and Mac app `.icns` files.
- **Agent status hooks are safe to leave behind.** If Ghostties is removed, the Claude Code and Codex status hooks quietly do nothing. The Codex hook is added once and stays removed if you remove it.

### Fixed

- **Ghostties could freeze after the display slept, woke or changed resolution**, the next time you clicked into a terminal. Display refresh now starts and stops only on the main thread (from upstream Ghostty).
- **Keyboard focus stays in the browser.** After Cmd+T, closing or switching a tab, or pressing Return in the address field, the browser keeps the keys, so the next shortcut reaches it without clicking first.
- **Browser tabs work.** The tab strip's + used to add a tab with no page.
- **The project header + sits exactly where the count was.**
- **Leftover Ghostty names and links** in the app and website now say Ghostties.

---

## [0.5.0-beta.27] — 2026-11-08

Sessions that need you now say what they need right in the sidebar, and you can approve or deny Claude Code's permission prompts from the row. Projects show their own icons, and Cmd+, opens a Settings window for projects, appearance and themes. The whole window follows your terminal theme, Ghostties ships its own light and dark theme by default, Claude Code status works without setup, and closing the browser no longer closes the window.

### Added

- **Approve or Deny from the sidebar.** When Claude Code asks permission to run something, its row shows Approve and Deny. Approve answers that one prompt with "Yes", never "always allow"; Deny cancels it. Both go only to that session's terminal, and only if the same prompt is still showing. A session split into several panes shows "Answer in terminal →" instead.
- **Sessions that need you ask their question in the row.** The question shows inline with "Answer in terminal →", and the hover card leads with it too.
- **Projects show their own icon.** Ghostties finds a project's favicon or app icon and draws it in the project tile, in the full list and the rail, in place of the monogram.
- **A Settings window.** Cmd+, opens Settings at your projects, where you can change a project's name, its icon (Auto, Monogram or an image you choose), its new-session default and its templates. General and Appearance panes hold app-wide settings: General says where your config file lives and how to switch the update channel. An Open Config File button is always there, and the config file itself is never written.
- **Pick a theme in Settings.** Settings → Appearance shows themes as a 3×3 grid with a search field, with separate Light and Dark picks. A theme set in your config shows up as Custom. A pick beats `theme =` in your config until you choose Use Theme from Config or Reset to Ghostties; explicit `background`, `foreground` and `palette` lines in your config still win.
- **Pick a theme from the composer.** Type `theme` in Cmd+T, or `/theme` and a name, to browse the same grid. Moving through it previews the whole window live; Return keeps the theme, and Esc, clicking away or closing the window puts the old one back.
- **Appearance Mode.** Settings → Appearance has a System, Light or Dark switch.
- **Claude Code status works without setup.** On launch, Ghostties adds its status hook to `~/.claude/settings.json` once, keeping your existing settings and hooks. It never creates the file if Claude Code isn't installed, and leaves a file it can't read untouched. Before, "needs you" and the status glyphs stayed blank until you pasted the hook in by hand.

### Changed

- **The whole window follows your terminal theme.** With a theme other than the Ghostties theme, the sidebar, canvas and toolbar pills take their colors from it, and sidebar text is kept readable against them. A few themes can't reach that contrast and fall back to plain white or black text.
- **Ghostties Light and Ghostties Dark are the default theme.** The terminal background matches its card: a warm off-white in light, near-black in dark. A `theme =` in your config still wins.
- **Dark mode is darker.** The canvas behind the terminal is near-black, and the card shadow is retuned for both appearances: a faint dark shadow in light, a faint light glow in dark. The tray shadow in light sits a little tighter. History and the triage card follow the darker canvas.
- **The selected session is a thin outline over a tint.** It crossfades from the old row to the new one whether you click or use the keyboard. With Reduce Motion on, it only fades.
- **Pinned projects come first, then the rest alphabetically.** Pinned projects keep the order you give them; the two groups are separated by space, not a divider.
- **"N need you" counts only sessions that are waiting on you.** An idle session no longer counts.
- **Project tile monograms use the main text color**, a little more contrast in every theme.
- **Resting on the edge of a closed sidebar slides the full sidebar out and moves the terminal over**, instead of floating a separate bar over it. Drag its edge to resize it. It closes when the pointer leaves, Cmd+S keeps it open, and it never changes whether the sidebar stays closed next time.
- **Cmd+T then Return opens a Shell** in the project you picked, including after you type the project's name, even when Browser is that project's default or last-used template.
- **Closing the browser asks first.** Stop in the sidebar, or Cmd+W on the active browser, asks "Close browser?", says how many tabs will close, and closes only the browser. Focus moves to a running terminal in the same project.
- **The Install gt row is gone from the welcome sheet.** It only worked from a copy of the source code. The welcome sheet now shows whichever sidebar view you use.

### Fixed

- **Closing or stopping the in-app browser no longer closes the window.**
- **A web page that closes itself closes only its tab**, or the browser if it was the last tab. Before, nothing happened.
- **Opening the browser's DevTools no longer breaks the page.**
- **Revealing the sidebar in a narrow window keeps the terminal at its minimum width.** The sidebar narrows to fit, and if even its narrowest width can't fit, it slides over the terminal instead of pushing it.
- **The terminal card keeps its shadow after a light or dark switch.** It used to vanish until the sidebar mode changed.

---

## [0.5.0-beta.26] — 2026-10-12

The sidebar gets a third state, a narrow rail that morphs from the full list and opens when you rest on it, a glass tray, and one list of projects, and session status is back at a glance: spinner, `?`, check and cross glyphs return on the right of every row in the full list, and are centered in the rail. There is now one composer, a centered single line, and Cmd+T can resume a past session from it. Ghostties also moves onto the latest upstream Ghostty.

### Added

- **A collapsed sidebar rail.** The sidebar now has three states: the full list, a narrow rail of session icons, and fully closed. Cmd+S toggles between the full list and the rail; Cmd+Shift+S closes the sidebar completely. Dragging the edge snaps between rail and full width. It is one list that resizes in place, not two views swapped: labels fade out in reverse reading order on the way to the rail and drift back in on the way out, and the terminal resizes in step with the sidebar edge. The motion is a spring; opening overshoots slightly, closing doesn't. With Reduce Motion on, it snaps with a short fade. In the rail, status glyphs are centered. Session shortcuts (Cmd+W, Cmd+1–9, next and previous session and project) work there too.
- **Rest on the rail to open the sidebar.** Hold the pointer on the rail for just over a second and the full list opens, pushing the terminal over just like Cmd+S, then closes shortly after the pointer leaves. Clicking a session acts, then collapses the sidebar; clicking elsewhere collapses it too. Cmd+S while it's open keeps it open. The rail no longer shows a popover on hover.
- **Hover a session in the full list to see what it needs or is doing.** A session that needs approval shows what it wants to run and why. A running session shows your last prompt and the current step. Esc dismisses it while your pointer is on the card.
- **Resume a past session from Cmd+T.** In the composer, press ↓ to list your past sessions under Resume, then your Templates below them; typing filters both. Each section shows three rows, then a "Show N more" row. Return on a past session resumes it.
- **View → Refresh Appearance** re-applies the current light or dark appearance to every terminal, for a window that still shows the wrong colors.
- **Templates are managed in Project settings.** Right-click a project, in the list or the rail, and choose Settings…. Create, edit, duplicate, pin and delete templates in a Templates section there. Templates are shared across projects, and changes apply immediately, without Save or Cancel.
- **Rail buttons are announced by VoiceOver** with the session name, project and status.

### Changed

- **Status glyphs are back on session rows**, on the right edge: a spinner while a session is working, `?` when it needs you, a check when it's done, a cross on error, and nothing when it has stopped. Sessions listed under a project in the Projects tab show the same glyphs instead of a ghost.
- **There is now one composer.** The New Session button in the tray and Cmd+T open the same centered single-line composer.
- **Cmd+Shift+E no longer toggles the sidebar.** Cmd+S toggles it (it already worked as a hidden shortcut), and Cmd+Shift+S closes it completely.
- **The sidebar is wider by default**, 256pt instead of 220pt.
- **The default theme now follows macOS.** With no theme set, Ghostties uses Apple System Colors and switches between light and dark with your system appearance. A theme in your config still wins.
- **Ghostties now builds on the latest upstream Ghostty** (Zig 0.16), bringing in its fixes, including word selection that stops at hard line breaks and a crash fix for tmux `list-windows`.
- **New Session moved to a + button in a glass tray at the bottom of the sidebar**, shared by the full list and the rail. The tray is two Liquid Glass capsules (solid when Reduce Transparency is on): New Session and New Project (a folder icon) in one, the sidebar toggle in the other. New Project opens the folder picker, then the composer for the new project. Hovering a button highlights it: the sidebar toggle fills its whole button, and the + and folder highlight has a visibly rounded corner. The session list scrolls under the glass instead of stopping above it, and the glass has a light and a dark look: the dark tray tints dark with a dark rim.
- **Projects are one list by default.** Each project is a header with a monogram tile, its name and its session count; click it to fold the project, or drag it to reorder projects. A project with no live sessions shows dimmed with a count of 0. Sessions is still its own view (Cmd+Shift+2). In the rail, each project's sessions sit in a column headed by its monogram.
- **Easier-to-read sidebar text.** Secondary text and project cards in the sidebar have more contrast in light and dark mode. In light mode a project card is now a lighter lift instead of a darker shade.
- **Projects with no sessions now read at accessible contrast.**
- **Pin projects to the top.** Right-click a project and choose Pin to keep it at the top of the sidebar and the rail; Unpin puts it back in its place. Dragging keeps a project with the pinned or unpinned ones it sits among.
- **The selected session row is tinted**, with a faint shimmering rim, in the full list and in the rail. The same chip slides between rows as you move through them, in the rail and in the Sessions and History lists.
- **Sidebar sizes sit on an 8pt grid.** Project and session tiles are 32pt in the full list and 40pt in the rail, with 16pt icons and status glyphs. A large project tile grows its header so the card still encloses it.
- **Smaller sidebar motion is spring-driven too.** Folding a project and its chevron, the count badge on a folded project, the hover lift on tray buttons, and the gap that opens as you drag to reorder all settle with a light spring. Opacity never bounces.
- **Terminals now have 20pt of padding by default.** Your own `window-padding-x` and `window-padding-y` settings still win.
- **A fully closed sidebar opens as a hover bar.** Rest the pointer at the window's left edge and the full sidebar slides out over the terminal in its own card. Drag its edge to resize it. It closes when the pointer leaves it. Cmd+S, Cmd+Shift+S or the View menu still reopen it for good, and resting on the rail still opens the full list.
- **The closed-sidebar hover bar now takes the sidebar's background** and casts the canvas shadow over the terminal.
- **Rounder corners.** Terminal, browser and History cards and the tray pills now share 12pt corners. The tray's shadow is lighter and sits lower in light appearance.
- **Return on a project opens a shell.** In the composer, highlight a project and press Return to start a shell there. Clicking a project still switches the composer to it.

### Removed

- **The zero-chrome composer style and the old template card** are gone. A saved composer style setting is ignored.
- **The "Experimental Composer Field" item in the View menu is removed.** The single-line composer is the only composer, so there is nothing left to switch.
- **Sessions can no longer be pinned; pinning is for projects.** The sidebar and History no longer offer to pin a session, and sessions you pinned before show in their project like the rest. Pinned templates in the composer are unchanged.
- **Removed the Orchestrator template and the Linear Sync preset.** Built-in templates are now Shell, Claude Code, Codex and Browser. Past Orchestrator sessions still show in the sidebar and reopen as Claude Code.
- **The Linear Sync preset an earlier beta copied into `~/.ghostties/presets` is removed on upgrade**, unless you edited it.

### Fixed

- **Release builds no longer ship with code-coverage instrumentation.** The app no longer drops stray `default.profraw` files into the folder it ran from.
- **Every terminal follows macOS light and dark.** Sessions in the background, and windows that were hidden, kept the old colors after you switched appearance.
- **A session moves to the project whose folder it is working in.** When you `cd` into another project's directory, its sidebar row follows.
- **Typing a project's name in the composer now reaches that project.**
- **The first Return on a new branch creates its worktree.** Under load it could be rejected, and you had to press Return a second time.
- **Deleting a template that sessions use now names those sessions** in the warning (the first three, then "and N more").
- **Closing the embedded browser no longer crashes the app.**

---

## [0.1.0-beta.25] — 2026-09-15

The composer gets a new single-line look, on by default: a floating field with no card chrome, previewing your destination as ghost text. A zero-chrome style is also available for anyone who wants the field with nothing else on screen. The ghost-text field itself is on for everyone. A session's terminal now survives its agent exiting. The sidebar gets a rebuilt session view: unified Active / Inactive / Archive sections, pinning and drag-reorder, Resume alongside Start Fresh, and a quieter status glyph in place of the ghost icon.

### Added

- **Pin sessions in the sidebar, and drag between sections.** Dropping a session on Active relaunches it; drop zones and auto-scroll make reordering visible as you drag.
- **Resume picks up where a session left off.** The row's context menu offers Resume (when a saved conversation exists) alongside Start Fresh, for both Claude Code and Codex sessions.
- **A zero-chrome composer style** — the field alone, no card, no results list until you type — for anyone who wants the minimum possible surface.

### Changed

- **Single-line is now the composer's default look**, replacing the card-based style: a floating field that previews your destination as ghost text, with results appearing only once you start typing or press ↓. The old card-based composer is gone.
- **RECENT / TEMPLATES / PROJECTS / COMMAND section headers are back** above the composer's results list, so the list reads as browseable groups again instead of one flat stack.
- **A thin footer strip shows only the key chords that are live right now** (Return, Tab, arrows, Undo), replacing the old static four-chord row — and it never doubles up with an error message or the new-template naming prompt.
- **The ghost-text composer field is now on for everyone**, previewing your destination — project, branch, template — as you type instead of requiring you to turn it on first. The old toggle in View → Experimental Composer Field still exists if you want it off.
- **Tab in the composer accepts one segment plus a space**, never a chevron. Typing a name and hitting Tab used to insert `>`, which could get read as an explicit branch declaration you didn't intend.
- **Active, Inactive, and Archive now follow one rule everywhere** — a session or project counts as Active exactly when its terminal is alive, in both the session and project views.
- **A row's status now shows as a single glyph** — a spinner while it's working, `?` when it needs you, `✓` when it's idle or done, `✕` on error — replacing the ghost-based indicator.

### Fixed

- **Typing a branch name that doesn't exist now offers to create it**, instead of silently trying to run it as a shell command. The "Run" reading still shows as a separate option alongside it.
- **Abandoning a just-created template's edit sheet no longer leaves a junk, unconfigured template behind.** Opening "New template" and then dismissing without saving (Cancel, Esc, or clicking outside) used to persist an empty `command: nil` row forever.
- **Closing a session after its agent exits works like closing any other shell.** The terminal used to show "Process exited. Press any key to close the terminal." the moment Claude Code (or another agent) quit; it now drops back to a normal shell prompt and closes the same way a plain terminal session does.

---

## [0.1.0-beta.24] — 2026-08-31

The session composer's field row gets trailing project/branch controls in place of the old resolution line, template pinning, and an experimental ghost-text autocomplete field you can opt into. Sidebar status now reads what Claude Code is actually doing rather than guessing at it from terminal text.

### Added

- **Pin templates in the composer.** Right-click a template row for Pin/Unpin — pinned templates stay at the top of the list, ahead of your recents.
- **An "Add project…" row** where the composer used to just say "No matches" if you have no projects yet.
- **Experimental ghost-text composer field**, opt-in from View → Experimental Composer Field (off by default). As you type a session name, it previews the full destination — project, branch, template — as greyed-out ghost text, and Tab accepts one segment at a time instead of committing the whole thing at once.
- **Typing `>` to target any branch in the repo now works**, not just branches that already have a worktree — Ghostties offers to create one on the spot if it doesn't.

### Changed

- **The composer field row drops its resolution-line text** in favor of two small trailing buttons — a chevron for the project picker, a branch glyph for the branch picker — shown inline instead of underneath the field.
- **Template rows in the composer are single-line now**, with the pin glyph or "recent" label trailing instead of a subtitle underneath.

### Fixed

- **Sidebar status now reflects what Claude Code is actually doing,** instead of inferring it from terminal output — an idle session stops reading as if it needs you. Requires a one-time hook setup in `~/.claude/settings.json`; the snippet ships in `~/.ghostties/hooks/ghostties-status.sh`.
- **The composer's results list no longer opens with dead space below a short list**, and stops growing past its cap on a long one.
- **The composer card now resizes cleanly to fit its content at every window width**, instead of clipping or leaving extra space.

---

## [0.1.0-beta.23] — 2026-08-17

A small fix release: idle Claude Code sessions stop reading as if they need you, and sidebar session names stay in sync.

### Fixed

- **Idle Claude Code sessions no longer show up as needing your attention.** Claude Code's terminal never emits the shell-prompt marker Ghostties used to detect "waiting for input," so every session went quiet and immediately looked like it needed you. Silence with no other evidence now reads as idle for agent sessions; plain shell sessions are unaffected.
- **Session names fully shed the leading status glyph.** A prior fix stripped it from new names, but a title shaped like "repo | ✳ Claude Code" — the actual production shape — could still leak the glyph in the second segment, and already-stored names with a glyph baked in weren't cleaned up. Both are fixed now, including self-healing existing names on their next sync.
- **The Sessions tab shows a session's current name and status without needing a tab toggle first.** Renaming or a terminal title change could sit stale on screen until you switched away and back.
- **Guarded against a rare case where a window's terminal or browser shadow could disappear.** Unverified against a live repro, but a code-level gap (shadow path rebuilding from empty bounds) is now closed defensively.

---

## [0.1.0-beta.22] — 2026-08-09

The Sessions tab gets a real Inactive zone, session keyboard shortcuts, and a titlebar fix that finally sticks.

### Added

- **Active, Inactive, and Archive zones in the Sessions tab.** A session you've stopped now lands in its own Inactive zone instead of Archive, so "still running," "stopped this launch," and "from a while ago" read as three different things instead of one crowded list.
- **Keyboard navigation for sessions.** `Cmd+T` opens a new session, `Cmd+W` closes the current one (confirming first if it's still active, and closing the window if nothing's left running), and `Cmd+1` through `Cmd+9` jump straight to a session by its position in the sidebar.
- **A built-in Codex template** alongside Shell and Claude Code in the New Session picker.
- **Terminal install options.** Install without the DMG: `brew install --cask seansmithworks/tap/ghostties` or `npx ghostties-install`.

### Changed

- **One "+ New" button per tab.** Projects and Sessions each get a single labelled button for starting something new, replacing the old icon-only button and full-width row.
- **The overlay sidebar floats like the others now.** In overlay/hover mode the terminal card had lost its inset, rounded corners, and shadow; it now matches the pinned and closed modes.
- **Tasks removed from the Sidebar View menu.** Projects and Sessions remain.
- **The session context menu's "Remove" is now "Delete."** It permanently deletes the session with no undo — the old label read like it moved the session to Archive instead.

### Fixed

- **The window titlebar now matches your actual terminal theme.** It was drawing from a fixed color instead of your theme's real background, so it could look mismatched against the terminal below it. It now always tracks the same background your terminal renders.
- **`Cmd+Shift+[` and `Cmd+Shift+]` cycle sessions in the order you actually see them** when the Sessions tab is open, instead of the Projects tab's order.
- **Stopped sessions land in Inactive instead of vanishing.** They were being swept straight into Archive as soon as they stopped.
- **Stopping one session no longer disturbs other running sessions.** A stale internal cache could hold back status updates for sessions that were still running, whenever a different session had just stopped.
- **Archive stays collapsed when there's nothing active**, instead of forcing itself back open every time you close it.
- **Archive sorts by when a session was last active**, not by the order it happened to be added.
- **Session names no longer echo just the repo name plus boilerplate** — a title like "my-project | Claude Code" duplicating the row's own subtitle.
- **Session names no longer flicker through spinner characters, bare directory names, or truncated paths.** Claude Code's terminal title changes rapidly while it's working; Ghostties now filters those out and keeps only genuinely informative titles.
- **Pressing Esc while renaming a session reverts it**, instead of committing whatever you'd typed so far.
- **The sidebar re-clamps its width correctly when you shrink the window**, so it can no longer end up wider than the window itself.
- **Next Project and Previous Project grey out in the menu when there's nothing to cycle to**, instead of sitting there as if they'd do something.

---

## [0.1.0-beta.21] — 2026-08-01

The Sessions tab gets its own character, names that keep themselves current, and a round of security hardening.

### Added

- **Session names that keep themselves current.** A session's name in the sidebar now follows the title Claude Code sets, so a row tells you what that agent is actually working on instead of showing a generic label. Rename a session yourself and your name wins — Ghostties stops syncing that one. Right-click and choose **Sync name automatically** to hand it back.
- **A ghost for every session.** Each session in the Sessions tab now has its own ghost character, tinted by status, in place of the plain dot. A session keeps its ghost across relaunches.
- **Collapsible Active and Archive sections.** The Sessions tab splits into Active and Archive, and each one folds away. Ghostties remembers which you left open.

### Changed

- **The Sessions list holds still.** Rows used to reshuffle themselves by most recent activity, so the list rearranged under you while you were reading it. Order is now stable.
- **Status colors across the sidebar.** Green means working, blue means your turn, gold means a decision is waiting, orange means long-running, red means something went wrong.

### Fixed

- **`Cmd+Shift+[` and `Cmd+Shift+]` cycle sessions again.** The shortcut only worked when focus was outside the terminal — which is almost never, in practice. The terminal was claiming the key combination for its own tab switching before the menu ever saw it.

### Security

- **Updated Sparkle to 2.9.4**, which fixes two vulnerabilities in the update framework (CVE-2026-47121 and CVE-2026-47122).
- **MCP server discovery now reads only your own configuration.** Ghostties also used to look for MCP configuration inside the project folder you opened, so opening someone else's repository could offer to launch a program that repository shipped. It now reads from `~/.ghostties/` only.
- **Narrowed what the app is permitted to do.** The shipping build no longer requests two hardened-runtime exceptions it never needed.
- **Session launcher scripts are cleaned up** when a session ends, and anything left behind for more than a day is swept away at launch.
- **Fixed a path-handling flaw in `gt done`** that let a crafted task name reach files outside the task directory.

---

## [0.1.0-beta.20] — 2026-07-20

Quality-of-life improvements to the workspace sidebar — resize it, rename sessions in place, and jump between live agents from the keyboard.

### Added

- **Drag to resize the sidebar.** Grab the sidebar's trailing edge and drag to make it wider or narrower. Ghostties remembers your width separately for the Sessions and Tasks views, so each stays how you left it.
- **Rename, stop, and relaunch sessions from the Sessions tab.** Right-click any row in the Sessions tab for a menu matching the project view — Rename, Stop, Relaunch, Remove. Renaming happens inline, right on the row.
- **Cycle through live agents from the keyboard.** `Cmd+Shift+]` / `Cmd+Shift+[` now step through your running sessions in sidebar order (or through task zones in Tasks view). Project cycling moved to `Cmd+Ctrl+]` / `Cmd+Ctrl+[`.

### Changed

- **The Sessions list trims itself at launch.** It used to keep every agent session you ever started. It now keeps everything from the last 30 days plus each project's 15 most recent, so the list stays tidy without touching any of your actual work.

---

## [0.1.0-beta.19] — 2026-07-05

The workspace stays responsive when several agents are running at once.

### Fixed

- **Running multiple agents no longer pins the CPU.** With a few Claude Code sessions streaming at the same time, the workspace could peg a core and beachball the app until you force-quit it. The sidebar was rebuilding itself on every terminal-title change — many times a second, per session — and redoing that work for every project row whether or not anything had actually changed. Activity updates are now throttled, and the sidebar only redraws the rows that changed. The app keeps up under real multi-agent load.

### Performance

- Task list reloads incrementally — only the task files that changed are re-read, instead of re-parsing every task on any file-system event.

---

## [0.1.0-beta.18] — 2026-06-19

The first build delivered to existing users over the air — it confirms auto-updates work end to end. No other changes from beta.17.

---

## [0.1.0-beta.17] — 2026-06-19

Auto-updates work now, and the workspace sidebar no longer freezes the app.

### Fixed

- **Auto-updates now work.** "Check for Updates" was silently doing nothing in beta.16 — a permission-request wedge stalled Sparkle, and the in-app update notification never rendered in the workspace window. Ghostties now checks for updates in the background and shows a notification pill when a new version is ready. *One catch: because the updater itself was broken in beta.16 and earlier, you'll need to install this build manually — but updates after this one will arrive on their own.*
- **Sidebar no longer freezes the app.** Opening the project sidebar could peg the CPU and beachball the window. Fixed.

---

## [0.1.0-beta.16] — 2026-05-18

The tasks sidebar is now fully wired up, with six status zones, Linear preset support, and a complete `gt` CLI.

### Added

- **Six-zone task sidebar** — Inbox, Backlog, Running, Needs You, Review, and Graveyard lanes are all live. Done tasks no longer appear in Inbox.
- **Linear Sync preset** — a "Linear Sync" template in the New Session picker pre-configures the MCP server with your Linear workspace. Source dots show indigo for Linear-sourced tasks, sage for shell tasks.
- **`set_task_fields` MCP tool** — agents can write back worktree path, PR URL, branch name, and PR state directly into task files.
- **Sessions tab** — sidebar now has a recents tab showing recent terminal sessions alongside tasks.
- **New Session template picker** — flyout menu now shows available agent templates when starting a new session.
- **Sidebar View submenu** — Sessions/Projects toggle moved to the View menu and grouped with other sidebar layout options.
- **Wordmark animation** — assembly/erosion loop for empty terminal panes. Off by default; opt in with `defaults write com.seansmithdesign.ghostties ghostties.emptyStatePhysics.wordmark -bool true`.
- **`gt smoke`** — new subcommand for automated task-state verification.
- **Claude Code template default** — new sessions default to the Claude Code agent template.
- **`install-gt.sh`** — installer script for the `gt` CLI with PATH setup guidance.

### Fixed

- **"Check for Updates" visibility** — progress and result messages now appear correctly in hidden-titlebar and tabbed windows (previously only showed in standard windows).
- **Auto-update channel** — channel is now user-controllable via `defaults write com.seansmithdesign.ghostties ghostties.autoUpdateChannel beta` (or `stable` / `tip`). Previously hardcoded.
- **`gt done` speed** — done command is noticeably faster with cleaner progress output.

### Performance

- Suppressed 1Hz sidebar re-render when session states haven't changed — reduces CPU overhead while Claude is running.

---

## [0.1.0-beta.15] — 2026-05-05

Polish and stability fixes following the beta.14 smoke test.

### Fixed

- Dark mode titlebar now matches the canvas background color (previously showed a mismatched gray)
- Fullscreen icon position in the toolbar corrected
- Canvas corner radius is now consistent on all four corners
- Shadow depth between the browser panel and terminal panel is now consistent
- Sparkle update-available toast is no longer shown in release builds (debug-only now)

### Quality

- All upstream Ghostty tests pass — full test suite is green

---

## [0.1.0-beta.14] — 2026-04-30

First beta with a production-quality icon and an onboarding experience on first launch.

### Added

- New production app icon
- Debug builds use a distinct blueprint-style icon so it's easy to tell Dev from Release at a glance
- Onboarding sheet appears on first launch — includes welcome copy, links to send feedback, and a version footer
- Tasks panel now shows a "preview" callout card instead of an inline alert
- Honest placeholder copy in places that aren't fully wired up yet

### Changed

- Fresh installs now default to showing the project sidebar first (previously opened to an empty state)

---

## [0.1.0-beta.13] — 2026-04-30

Window controls alignment and the first version of task row interaction.

### Fixed

- Traffic light buttons (close / minimize / zoom) are now correctly centered in the titlebar — previously they floated slightly off

### Added

- Sidebar row-click v0 — clicking a task row now lets you interact with it

---

## [0.1.0-beta.12] — 2026-04-28

First distributable build. Ghostties can now be installed and kept up to date automatically.

### Added

- First full DMG bundle with notarization — Ghostties is now installable like any other Mac app
- Sparkle auto-update wired to ghostties.org — the app will notify you when a new beta is available
- Row-click interaction across the task list (12 interaction units shipped)
- Privacy and support pages live at ghostties.org

---

[0.1.0-beta.19]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.19
[0.1.0-beta.18]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.18
[0.1.0-beta.17]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.17
[0.1.0-beta.16]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.16
[0.1.0-beta.15]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.15
[0.1.0-beta.14]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.14
[0.1.0-beta.13]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.13
[0.1.0-beta.12]: https://github.com/SeanSmithWorks/ghostties/releases/tag/v0.1.0-beta.12
