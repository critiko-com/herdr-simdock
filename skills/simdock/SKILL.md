---
name: simdock
description: Look at and use the iOS simulator shown in Herdr's SimDock panel - screenshots, taps, typing, rotation, folding. Use when running, testing or checking an iOS app while working in Herdr, or when the user mentions the simulator panel.
---

# SimDock

SimDock shows an iOS simulator inside Herdr. Each Herdr space has its own, and the
`simdock` command uses the one of the space you're in, on screen or not. While the
user looks at your space, each of your touches shows as a blue dot.

The command is `~/.config/herdr-app/mods/simdock/simdock`. Run `simdock help` for all of it.

```sh
simdock use "iPhone 17"           # choose this space's simulator and start it
simdock status                    # name, UDID, size in points
simdock show                      # open SimDock beside you for the user
simdock tap 200 420 --shot        # tap, wait until still, print a screenshot's path
simdock type "안녕 hello" --shot   # into the focused field, any language
simdock swipe 200 700 200 200     # or: simdock scroll down
simdock key cmd-a backspace       # enter, tab, escape, arrows, cmd-... 
simdock keyboard                  # show or hide the on-screen keyboard
simdock home | rotate | lock | fold open
```

## How to work

1. `simdock status`. If this space has no simulator yet, pick one from
   `simdock devices` that no other space uses, and `simdock use <name>`. If all are
   taken, make one: `xcrun simctl create "iPhone (my repo)" "iPhone 17"`. Someone may
   be using a simulator that is already on: ask before you choose it. `--share`
   takes one that another space uses: only if the user says so.
2. Build, install and launch with that UDID:
   `xcodebuild ... -destination "id=<UDID>"`, `xcrun simctl install <UDID> <App.app>`,
   `xcrun simctl launch <UDID> <bundle id>`.
3. `simdock screenshot` and read the picture it names. One pixel is one point, so
   the position of something in the picture is where to tap. No conversion. If
   your viewer shrinks pictures, scale back to the size `simdock status` prints.
4. Act with `--shot` and read the new picture before the next step. Don't guess
   positions from an older one: scrolling, rotating and folding move everything.
   If a tap did nothing, you probably missed: aim at the middle of the control.

If an iOS feature fails only here (contacts, push, widgets), its service may be
turned off: `simslim status <UDID>`.

Text goes to the focused field, so tap it first. A blinking cursor never holds
still, so `--shot` can take up to 4 seconds there.

In sandboxed shells it needs access to 127.0.0.1, `~/.config/herdr-app/data/simdock`
and `~/Library/Caches/herdr-simdock`.
