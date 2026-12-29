# How it works

The reasons behind the code. Read this before changing it.

```
Herdr panel (main.js)  <- 127.0.0.1, JSON lines ->  simdockd  <- pipe ->  guest (in the simulator)
        |                                               |
   shows JPEG files  <---- mods/simdock-frames ---------+
                                                        |
simdock command (agent.swift)  <- 127.0.0.1 ------------+
```

## Pictures

- `simdockd` reads the simulator's screen through CoreSimulator and writes JPEGs to a ring of 12 files, at most 30 a second.
- Herdr shows an image only from a file in its home, and shows nothing while a changed file loads. So all 12 are stacked, and a new one comes to the front after 200 ms.
- The first picture waits 800 ms. Until then Herdr shows whatever that file held before, maybe another simulator.
- The files live in their own mod. A write inside `mods/simdock` would reload SimDock.
- The files are named after the simulator, so going back to one shows its last picture at once.
- A covered window gets one picture a second. Without a panel there are none.

## Touch and keys

- `guest` creates its own touch screen, keyboard and buttons inside the simulator (`HIDVirtualEventService`).
- The older way, `IndigoHIDMessage...`, stops working once Xcode's Device Hub has seen the simulator. Only restarting its `backboardd` brings it back, and that closes every app. It remains as a fallback.
- A wrong target number in an Indigo message crashes `backboardd`. Don't experiment with them.
- `displayUUID` ties a touch screen to a display. `CADisplay` calls them `primary` and, for the inner screen of a Duo, `primary-1`.
- Coordinates are fractions of the display as built, so `simdockd` turns them by the current orientation.
- A home swipe needs edge bits in the touch: `0x40000` plus the direction it moves on the display as built (up, left, down, right for turns 0 to 3). The values were read from the messages SimulatorKit makes.
- The keyboard is created on the first key, because iOS hides its own keyboard when one exists. Without `Authenticated`, iOS silently refuses ⌘V.
- Text a US keyboard can't type is sent as a Unicode event.
- Cancel each virtual device before `guest` exits, or it crashes.
- After the scroll wheel stops, the finger moves one point and back before it lifts. Otherwise iOS adds its own glide on top of the Mac's. It ignores a touch that doesn't move.

## iPhone Duo

- Both screens always report that they're on, but iOS blanks the one it isn't using. The helper shows the lit one (`follow`).
- Don't go by the hinge angle. iOS keeps the inner screen until about 20 degrees when closing, and can keep the cover past 130 when opening in small steps.
- The inner screen is built a quarter turn from how it's held.
- `guest` moves the hinge and reports every change, whoever made it.
- iOS lays apps out around the fold but draws them flat. Below 176 degrees `simdockd` bends the picture itself (`Bend`) and draws the device's body into it, on the panel's background color.
- Touches on a bent picture go back through the same math. Agents always use flat coordinates, and their screenshots are flat.

## Other simulator quirks

- Phones refuse to turn upside down, so Rotate skips it there. The helper remembers how the device is held, because apps may refuse to follow.
- Xcode 26 and later ignore the old Home button message. Home opens SpringBoard instead.
- `simctl pbcopy` does nothing in Xcode 27.3, so `guest` sets the clipboard.
- Siri is a long press on the side button.
- Simulator objects are remote proxies. Call their methods; key-value coding fails on many of them.

## Spaces

- `data/simdock/spaces.json` in Herdr's folder says which simulator each space uses. The panel and the `simdock` command both read and write it, so it's the only truth.
- The side panel looks at it twice a second and goes with the space on screen. A pane belongs to the space it was opened in.
- A space without a simulator of its own shows a running one that no other space uses. That's only to look at: the command refuses until someone chooses.
- The command finds its space through `$HC_TERMINAL_ID` and `herdr-app ls`. Outside Herdr it goes with the space on screen.

## Helper

- `build.sh` compiles with the active Xcode, once per version of the sources and of Xcode. Nothing prebuilt is shipped.
- One helper per simulator, shared by every panel and agent that uses it. `simdockd start` returns the running one, or starts it. A lock keeps two from starting at once.
- After an update, a helper of the old build is replaced.
- Panels say `here` every 5 seconds. The helper drops one it hasn't heard from in 30, because reloading a mod can leave a connection open.
- It exits about 6 seconds after its last panel leaves, but not within a minute of an agent's last command, nor while it records.
- The first line a client sends must be the token. Other programs and web pages that find the port get nothing.
- Its port and token are in `data/simdock/run/<UDID>.json` in Herdr's folder, readable only by the user.

## Panel

- Mods are gpui-kit JavaScript, not a browser. No DOM, `setTimeout` or `TextEncoder`.
- `overflow_*_scrollbar()` wraps its element and drops its position and size. Put the scrolling part inside.
- A press outside a menu reaches the menu before the button under it. `shut` keeps that press from opening the menu again.
- Herdr doesn't load a mod in a tab until that tab is first on screen, and keeps it running afterwards. So agents have their own way to the helper and don't go through the panel, and a pane lets go of the helper while its tab isn't shown.

## iOS Services

- `services.js` calls the person's own `simslim`. Nothing of it is bundled.
- "Start only when an app needs them" is `simslim auto <udid> --no-reboot`. simslim starts a service when an app asks and stops it after 30 idle seconds.
- simslim 0.19.0 refuses `enable` and `disable` while `auto` is on, so the list is read-only then.
