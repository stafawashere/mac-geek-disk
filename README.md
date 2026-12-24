<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.png">
  <img src="docs/images/banner-light.png" alt="Mac Geek Disk">
</picture></p>

A file browser for macOS that shows what takes up your disk as a map, and lets you try out a new folder layout before any file moves.

It looks and works a lot like Finder, with icons, a list, columns and a gallery, but it's a separate app and Apple has nothing to do with it. The map is the fifth view. [mac-geek](https://github.com/stafawashere/mac-geek), my Claude Code plugin, can open a folder in it, but you don't need the plugin to use it.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/disk-map-dark.png">
  <img src="docs/images/disk-map-light.png" alt="The disk map of a home folder, with movies and downloads taking the most room">
</picture></p>

## Installing it

You need macOS 26 or later and Swift 6.2, which comes with Xcode 26. There's no download yet, so you build it yourself.

```bash
git clone https://github.com/stafawashere/mac-geek-disk
```

```bash
cd mac-geek-disk && ./build.sh --open
```

That puts Mac Geek Disk in `~/Applications` and the `mac-geek-disk` command in `~/.local/bin`, and running it again replaces both. The app isn't notarized. Your Mac built it, so it should open without a warning, but a copy you send to someone else will be stopped by macOS.

## Reading the map

Choose View > as Disk Map or press Command-5. Each block is a file or folder and its size on the map is its size on disk. The color of a file shows what kind it is. You can switch between blocks and rings, and double-clicking a folder zooms into it. Sizes are the space each file takes on the disk, the same figure `du` gives.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/gallery-dark.png">
  <img src="docs/images/gallery-light.png" alt="The gallery view of a folder of pictures">
</picture></p>

## Planning a layout

File > Plan Changes to This Folder starts a plan. You move, rename and trash things as usual and the map shows how the folder would look, but the files stay where they are. Undo works on the plan too.

Nothing happens on disk until you choose Apply. It then makes the changes in order and stops at the first one that fails. It never overwrites a file, and what you removed goes to the Trash. Edit > Undo takes the whole plan back while the window is open, and a record of each applied plan stays in `~/Library/Application Support/Mac Geek Disk/Journals`.

## Using the command

`mac-geek-disk` does the same work from Terminal. It prints JSON, except `map`, which saves a picture and prints where.

```
mac-geek-disk scan <folder> [--depth 2] [--limit 12]
mac-geek-disk sizes <folder>
mac-geek-disk map <folder> --out map.png [--style treemap|sunburst] [--plan plan.json] [--size 1600x1000] [--dark]
mac-geek-disk check plan.json
mac-geek-disk apply plan.json --journal journal.json
mac-geek-disk undo journal.json
```

`check` prints the sizes before and after a plan and changes nothing. `apply` needs a journal file, because that is what `undo` reads later. A plan is a folder and a list of steps:

```json
{
   "root": "/Users/me/Files",
   "steps": [
      { "makeFolder": { "_0": "/Users/me/Files/Archive" } },
      { "move": { "from": "/Users/me/Files/old.zip", "to": "/Users/me/Files/Archive/old.zip" } },
      { "trash": { "_0": "/Users/me/Files/Copy of notes.txt" } }
   ]
}
```

## Using it from other apps

A link opens a window on a folder. The first word is the view, so it can be `icons`, `list`, `columns`, `gallery` or `map`.

```bash
open "mac-geek-disk://map?folder=/Users/me/Downloads"
```

`mac-geek-disk://plan?steps=<plan as JSON>` opens the map with a plan on it, and someone still has to choose Apply in the window.

The map is also a library, `MacGeekDiskUI`, with an AppKit view you can put in your own app.

```swift
import MacGeekDisk
import MacGeekDiskUI

let tree = try await DiskTree.scanInBackground("/Users/me")
let map = DiskMapView()
map.show(tree)
map.onSelect = { node in print(node.map(tree.path) ?? "nothing") }
```

It draws any type that conforms to `SizeTree`, so the data doesn't have to come from a disk.

## Known limits

- APFS can store two copies of a file in the same space. Each copy is counted in full here, so deleting one may free less than the map says.
- Some folders can't be read until you give the app Full Disk Access in System Settings. When you point at one, the line above the map says it could not be read completely.
- The scan doesn't go into other disks inside the folder, or into folders that are only in iCloud.
- Opening a link while the app is closed can also open a second window on your home folder. I've seen it once and haven't fixed it.

## Tests

`swift test` runs them. [docs/resources.md](docs/resources.md) lists what I read while making it. I didn't copy code from any of it.

## License

MIT, see [LICENSE](LICENSE).
