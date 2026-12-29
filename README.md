# SimDock: a live iOS simulator for Herdr

Use any iPhone or iPad simulator from Xcode in [Herdr](https://herdr.dev)'s side panel, beside your terminals. Click it, type in it, fold it, and let your coding agent use it too.

![SimDock: an iPhone simulator beside the terminals in Herdr, and a half-open iPhone Duo. Devices: iPhone, iPad, iPhone Duo. You: click, swipe, type, rotate, screenshot, record, attach to a prompt, dark mode, 9:41 status bar. Your agent: taps and types by itself, checks its own screenshots, one simulator per repo, every touch shows](preview.png)

## Install

Paste this to an agent in Herdr:

> Install https://github.com/critiko-com/herdr-simdock in my Herdr. Follow its docs/install.md.

You need macOS and Xcode with at least one simulator. To do it yourself, see [docs/install.md](docs/install.md).

## Use

Switch to the SimDock layout with ⌘⇧L, or stay in yours and pick **Simulator beside this pane** from the command palette (⌘⇧P).

- **Touch and type.** Click, drag, scroll, Option for two fingers, your keyboard, ⌘V from the Mac.
- **Move it.** Home, rotate, lock, Siri, volume.
- **Capture.** Save a screenshot, record a video, or attach a screenshot to the agent in the tab.
- **Set it up.** Dark mode, a clean 9:41 status bar, zoom, any simulator you have.
- **One per repo.** Each Herdr space remembers its own simulator, and the panel follows you from space to space.

| Fold an iPhone Duo | Save memory |
|---|---|
| <img src="docs/images/half-open.png" width="360" alt="A half-open iPhone Duo in the panel, drawn bent like a book, with buttons to fold, half open and unfold it"> | <img src="docs/images/ios-services.png" width="360" alt="The iOS Services menu: memory in use, a switch to start services only when an app needs them, and the groups of services"> |
| Closed, half open or flat. It follows the hinge, and you can still tap anywhere on it. | *Device > iOS Services* starts background services only when an app needs them. Needs [simslim](https://github.com/MobAI-App/simslim). |

It works while Xcode's Device Hub is open. The panel speaks English and Korean.

## For your agent

The `simdock` command uses the simulator of the space the agent is in, even while you look at another one. Every touch shows as a blue dot.

```sh
simdock use "iPhone 17"
simdock screenshot
simdock tap 200 420 --shot
simdock type "hello"
```

The [skill](skills/simdock/SKILL.md) teaches it to your agent. You can also hand over a screenshot yourself, with the last button under the simulator:

![A simulator screenshot attached to an agent's prompt](docs/images/attach.png)

## Good to know

- You install it once, not per repo. Several repos at once need a simulator each: agents won't take one that another space uses.
- On first use it builds a small helper with your Xcode. That helper runs a program inside the simulator and talks to the panel on this Mac only.
- It relies on private parts of Xcode, so an Xcode update can break it. Made with Xcode 27.3 on Apple silicon.
- Adding photos fails with Xcode 27.3, because Xcode's own `simctl addmedia` does.

## More

[How it works](docs/how-it-works.md) · [Build it from scratch](RECIPE.md) · [Work on it](AGENTS.md)

## License

[MIT](LICENSE). `guest.m` is adapted from [serve-sim](https://github.com/EvanBacon/serve-sim) and the layout from Herdr's own, both [Apache-2.0](mods/simdock/helper/LICENSE-APACHE-2.0). iOS Services is the work of [simslim](https://github.com/MobAI-App/simslim) (MIT), which you install separately.
