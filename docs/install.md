# Install

Written for an agent. Run every step in order. Stop and tell the person if a check fails.

## 1. Check the Mac

```sh
herdr-app --version
xcode-select -p
xcrun simctl list devices available
```

- `herdr-app` prints a version.
- The Xcode path ends in `.app/Contents/Developer`. If not: `sudo xcode-select -s /Applications/Xcode.app`. Ask the person to run it.
- At least one iPhone or iPad is listed. If not, add one in Xcode > Settings > Components.

## 2. Tell the person what it does

SimDock runs programs. Say so before installing:

- It runs `xcrun simctl`, and builds a helper with their Xcode into `~/Library/Caches/herdr-simdock`.
- The helper runs a small program inside the simulator being shown.
- They talk over 127.0.0.1 with a secret token. Nothing leaves the Mac.
- It keeps which space uses which simulator in `data/simdock` in Herdr's folder.
- Screenshots and recordings go to the Desktop.
- It runs `brew install` only if the person clicks "Install it with Homebrew" under iOS Services.

## 3. Get the files

```sh
SRC=$(mktemp -d)/herdr-simdock
git clone --depth 1 https://github.com/critiko-com/herdr-simdock "$SRC"
```

Given a folder instead of a URL, set `SRC` to that folder.

## 4. Copy

```sh
HERDR="${HERDR_APP_HOME:-$HOME/.config/herdr-app}"
ls -d "$HERDR/mods/simdock" "$HERDR/mods/simdock-frames" "$HERDR/layouts/simdock.json" 2>/dev/null
```

If that lists anything, an older SimDock is there. Ask before replacing it. Don't rename: the code uses these exact names.

```sh
cp -R "$SRC/mods/simdock" "$SRC/mods/simdock-frames" "$HERDR/mods/"
cp "$SRC/layouts/simdock.json" "$SRC/layouts/simdock.svg" "$HERDR/layouts/"
```

## 5. Add the skill

```sh
for DIR in "$HOME/.agents/skills" "$HOME/.claude/skills"; do
  mkdir -p "$DIR" && cp -R "$SRC/skills/simdock" "$DIR/"
done
```

OMP reads `~/.agents/skills`. Claude Code reads `~/.claude/skills`. A running agent sees it in its next session.

## 6. Check

```sh
herdr-app check "$HERDR/mods/simdock"
herdr-app check "$HERDR/mods/simdock-frames"
"$HERDR/mods/simdock/simdock" help
```

The last one builds the helper, which can take a minute the first time. All three must succeed.

## 7. Show it

This changes the person's window. Their own layout stays as it was.

```sh
herdr-app do layout.switch --name simdock
"$HERDR/mods/simdock/simdock" devices
"$HERDR/mods/simdock/simdock" use "<a name from the list>"
"$HERDR/mods/simdock/simdock" screenshot
```

`use` gives this space its simulator. If one is already on, someone may be using it: ask which one to choose.

Done when the last command prints a path to a picture of the simulator.

Tell the person: ⌘⇧L goes back to their layout.

## Remove

```sh
HERDR="${HERDR_APP_HOME:-$HOME/.config/herdr-app}"
herdr-app do layout.switch --name main
rm -rf "$HERDR/mods/simdock" "$HERDR/mods/simdock-frames" "$HERDR/data/simdock" "$HERDR"/layouts/simdock.*
rm -rf ~/.agents/skills/simdock ~/.claude/skills/simdock ~/Library/Caches/herdr-simdock
```
