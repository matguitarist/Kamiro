# Kamiro

> [Version française](README.fr.md)

Your files, the Finder way, with the habits of Windows File Explorer. Kamiro is a native macOS 26 file manager that keeps Finder's Liquid Glass look and adds what switchers miss: real cut and paste, an address bar you can type in, details columns, folder sizes, disk usage, Properties, and a full right-click menu.

**[Download Kamiro](https://github.com/matguitarist/Kamiro/releases/latest/download/Kamiro.dmg)** · macOS 26 or later.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/browse-dark.webp">
  <img src="docs/screenshots/browse-light.webp" alt="Kamiro details view with editable address bar, sidebar, and columns">
</picture>

## Features

- **Views & navigation:** Details, Icons, and Columns views with tabs, Back/Forward/Up navigation, breadcrumbs, and an address bar you can click to type or paste any path.
- **Real Cut & Paste:** `⌘X` / `⌘V` dims cut items and moves them on paste, alongside copy, duplicate, rename, new file/folder, trash, progress tracking, and Undo.
- **Rich right-click menu:** New File, Copy Path, Open in Terminal (Terminal, iTerm2, Ghostty, Warp, Kitty, Alacritty, Rex), Compress, Extract Here, image/format Convert, and Properties.
- **Folder sizes & Disk Usage:** calculates allocated folder sizes (counting hard links once) and includes an interactive Disk Usage analyzer.
- **Finder-grade essentials:** Quick Look (`Space`), tags, grouping, column customization, iCloud Drive & external volumes, symbolic links (relative and absolute), and instant folder filtering.
- **English & French:** follows macOS or switches in Settings, with Sparkle auto-updates.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/icons-dark.webp">
  <img src="docs/screenshots/icons-light.webp" alt="Kamiro icon grid view">
</picture>

## Build

```zsh
./build.sh --open     # builds, signs, and installs ~/Applications/Kamiro.app, then opens it
swift test --scratch-path ~/Library/Developer/Kamiro/test-build
tools/selftest.sh
```

## Credits

Kamiro is inspired by [explorer-macos](https://github.com/preslav-panayotov/explorer-macos), [PowerClick](https://powerclick.kilicov.dev/), and similar projects; its code is its own. See [docs/INSPIRATIONS.md](docs/INSPIRATIONS.md).

## License

[MIT](LICENSE).
