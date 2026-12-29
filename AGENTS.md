# AGENTS.md

SimDock is a Herdr layout and mod that shows a live iOS simulator beside the terminals. People install the files as they are: there is no build step, no package manager and no server.

## Where things are

| Path | What |
|---|---|
| `layouts/simdock.json` | Herdr's `main` plus the button and the panel |
| `mods/simdock/main.js` | The panel: drawing, input, menus |
| `mods/simdock/device.js` | `simctl`, the connection to the helper, key codes |
| `mods/simdock/services.js` | iOS Services, through simslim |
| `mods/simdock/strings.js` | English and Korean text |
| `mods/simdock/helper/main.swift` | `simdockd`: pictures out, input in |
| `mods/simdock/helper/guest.m` | Runs in the simulator: touch, keys, buttons, hinge |
| `mods/simdock/helper/agent.swift` | The `simdock` command |
| `mods/simdock/helper/place.swift` | Which space uses which simulator, and which helpers run |
| `mods/simdock-frames/` | Holds the pictures. Never commit them |
| `skills/simdock/SKILL.md` | Teaches agents the `simdock` command |
| `scripts/check.sh` | Every check, for you and for CI |
| `docs/` | For agents: installing, and why the code is as it is |

Read [docs/how-it-works.md](docs/how-it-works.md) before you change the helper, input or pictures. Most odd-looking code is there for a reason listed in it.

## Try a change

Herdr runs its own copy. After every edit:

```sh
cp -R mods/simdock mods/simdock-frames ~/.config/herdr-app/mods/
cp layouts/simdock.* ~/.config/herdr-app/layouts/
herdr-app check ~/.config/herdr-app/mods/simdock
sh mods/simdock/helper/build.sh
```

Then look at it: `herdr-app do layout.switch --name simdock`, `herdr-app shot out.png`. A passing check doesn't mean it draws right. If the window is covered, `shot` is one frame behind: take two.

Before you commit, run what CI runs:

```sh
sh scripts/check.sh
```

Herdr's own API is in `~/.config/herdr-app/AGENTS.md` and `herdr.d.ts`.

## Test safely

- Use a simulator you made: `xcrun simctl create "iPhone (simdock test)" "iPhone 17"`. Delete it when done.
- Never send input to a simulator that was already running. Someone is using it.
- Run `simdock status` and check the name before any other `simdock` command.
- To test the panel without touching the person's window, run a second Herdr: set `HERDR_APP_HOME`, `XDG_CONFIG_HOME` and `XDG_STATE_HOME` to short scratch paths and `HC_SESSION` to a name, then start `/Applications/Herdr.app/Contents/MacOS/Herdr`.
- Check input on a phone, an iPad, and an iPhone Duo both folded and unfolded. They take different paths.
- Check with Xcode's Device Hub open.

## Rules

- No comments in code. If a reason matters, add a line to `docs/how-it-works.md`. The notice at the top of `guest.m` stays: its license requires it.
- Every text the person sees goes in `strings.js`, in both languages.
- Only Xcode is required. Anything else stays optional and is never bundled.
- Say it short, in plain English. README is for people, `docs/` for agents.
- If you change what it does, update `RECIPE.md`. It must describe only what works.
- CI runs on GitHub's Intel Macs, because its Apple silicon ones often never start. They have Xcode 26, so run the checks yourself with Xcode 27. Never on a self-hosted one: this repo is public, and anyone's pull request would run there.
- No secrets, personal paths or real project names in files or screenshots.
