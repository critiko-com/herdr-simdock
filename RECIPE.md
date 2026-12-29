# SimDock: iOS simulator

Herdr's main window with a live iPhone simulator docked on the right, beside your terminals. Pick any iOS simulator from Xcode, iPad and the folding iPhone Duo included, then click, swipe, scroll and type in it, rotate it, take a screenshot or record the screen. Your coding agent uses the same simulator: it taps, types and checks the result itself. Each space keeps its own, so agents in several repos can test their apps at once. It also opens as a simulator pane in any layout.

![SimDock](preview.png)

## What you see

Left to right:

- **Sidebar**, 268px: spaces, agents and a footer, as in Herdr's `main` layout.
- **Tab row**, 46px: tabs, Files and Changes, then a 118px space with a *Simulator* button: phone icon, 28px high, filled when the panel is open.
- **Terminals**, filling the middle.
- **Simulator panel**, 420px (300 to 1100), sharing the sheet's 11px corners and 1px divider. Top to bottom:
  - 36px row: *Edit*, *Device*, *View* menus, and a close button.
  - 34px row: the simulator's name and iOS version, which opens a list of simulators with a green dot on running ones. Then zoom out, fit, actual size, zoom in.
  - The device, centered: the live screen with rounded corners in a `#1b1b1d` body with a `#5b5b60` rim. A folded iPhone Duo is square along its hinge; a half-open one is drawn bent like a book, with a soft shadow at the fold.
  - A floating 38px toolbar: home, rotate, then fold, half open and unfold on a Duo, then screenshot, record, attach to agent.
  - One 26px line for what just happened.

Every color comes from the theme except the device's body. Text is 12 to 13px.

## How it behaves

- **Agents** look as they do in `main`: a spinner while working, a red badge when blocked, a dot when done, a ring when idle.
- **Screen:** click, drag, wheel, Option for two fingers. A drag from the bottom edge goes home. Clicking the screen gives it the keyboard.
- **An agent's touch** shows as a 30px blue dot with a white ring.
- **Folding** moves on screen as it does on the device, whoever folds it.
- **Menus** open under their button and close on a second click or a click elsewhere. *Edit* has the clipboard, *Device* the appearance, status bar, iOS Services, keyboard, photos, lock, Siri and volume, *View* the zoom.
- **iOS Services** shows memory in use, one switch to start services only when an app needs them, and the groups of services. Without simslim it offers to install it.
- **Screenshot and record** save to the Desktop. The line below names the file: click it to show it in Finder.
- **Attach to agent** pastes a screenshot into the prompt of the agent in this tab and doesn't send it.
- **Spaces:** each remembers its simulator, and the panel changes with the space on screen. A space without one offers *Choose a simulator*. The list says which other space uses a simulator.
- **No simulator on:** the panel says so and offers *Start it*. While connecting it shows a spinner.

## Built from

- `layouts/simdock.json`, a clone of `main` from Herdr 0.1.21. Added: block `simdock-button` in `tab-row` (`{"mod": "simdock", "props": {"part": "button"}}`), column `simdock` at the end of `sheet` with block `simdock-panel` (`{"mod": "simdock", "props": {"slot": "panel"}}`), and an option `language` (auto, en, ko).
- `mods/simdock`: `main.js` draws the button, the panel, or a plain pane without props. `device.js` talks to `simctl` and the helper, `services.js` to simslim, `strings.js` has both languages, `icons/` its own drawings.
- `mods/simdock-frames`: an empty mod whose folder holds the pictures.
- `mods/simdock/helper`: `main.swift` captures the screen and passes input on, `guest.m` runs inside the simulator, `agent.swift` is the `simdock` command, `place.swift` knows which space uses which simulator and which helpers run, `build.sh` compiles them.
- Shipped mods used: `sheet-tabs`, `spaces`, `agents`, `files`, `changes`, and the spinner of `workspace-chrome`.
- From `herdr`: `exec`, `readTextFile`, `writeTextFile`, `spaces`, `layout`, `layoutOptions`, `window`, `settings`, `agents`, `focused`, `nextCommand`, `pickFiles`, `run` with `layout.toggle`, `layout.hide`, `pane.focus` and `terminal.paste`.
- Programs: `xcrun simctl`, `swiftc`, `clang`, and `simslim` if installed.

## Watch out

- Images load only from files in Herdr's home, and a changed one is blank while it loads. Stack a ring of files. Keep it out of the mod's own folder, or every picture reloads the mod.
- Xcode's Device Hub cuts off the usual way to send touches. Make your own input devices inside the simulator.
- A scrollbar wraps its element and drops its position, so a menu needs an outer element.
- It needs macOS and Xcode, and uses private frameworks that change between versions.
- A mod doesn't load until its tab is first on screen, and keeps running once it isn't. Let go of the simulator while hidden. Agents in other tabs need a way to their simulator that doesn't go through the panel.
- Adding photos fails with Xcode 27.3, where `simctl addmedia` itself fails.

More in [docs/how-it-works.md](docs/how-it-works.md).

## Done when

- `herdr-app check` passes for `simdock` and `simdock-frames`.
- The panel shows a running simulator, and changes on the device show up in it.
- A click lands on the same spot of the device: folded, half open, unfolded and turned.
- Typing reaches the focused field, capital letters and symbols included.
- Touch and typing still work with Device Hub open.
- Rotate, home, screenshot and record work, and the files are on the Desktop.
- `simdock tap <x> <y> --shot` prints the path of a picture showing the result.
- Two spaces with a simulator each: the panel changes with the space, and agents typing in both at once reach only their own.
- Leaving the layout ends `simdockd` within 10 seconds, unless an agent used it in the last minute.
