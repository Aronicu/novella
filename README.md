<p align="center">
  <img src="static/logo.png" alt="Novella" width="360">
</p>

<p align="center">
  A minimalistic, self-hosted EPUB library and reader written in Odin.
</p>

---

## Features

- **Pure Odin** — single binary with embedded templates, styles, and [EPUB parser](epub/README.md)
- **Series & Volumes** — organizes `library/` folders into series and standalone `.epub` files
- **Web Reader** — chapter navigation, reading progress, history, and favorites
- **Accounts & Admin** — registration toggle, private series, and browser-based EPUB uploads (first user becomes admin)
- **Windows Tray & Headless Server** — native Windows tray/installer or `--server` mode for Linux and Docker

## Usage

### Windows

Download `novella.exe` from [Releases](https://github.com/Aronicu/novella/releases) and run it.

- Double-click launches the installer (or runs directly in portable mode) and starts the tray app.
- Right-click the tray icon to start/stop the server, open the web UI, scan the library, or edit settings.

### Docker

```sh
touch novella.db
docker run -d \
  -p 3000:3000 \
  -v ./library:/app/library \
  -v ./covers:/app/static/covers \
  -v ./novella.db:/app/novella.db \
  ghcr.io/aronicu/novella:latest
```

### CLI Flags

| Flag | Description |
| :--- | :--- |
| `--version` | Print the Novella version and exit |
| `--server` | Run the HTTP server without the tray UI |
| `--scan` | Scan `library_dir` into `novella.db` and exit |
| `--portable` | Skip the Windows installer and run from the current folder |
| `--install` | Force-launch the Windows installer |
| `--uninstall` | Remove the Windows installation (`--quiet` for silent) |

## Library Layout

```text
library/
├── Series Name/
│   ├── Volume 01.epub
│   └── Volume 02.epub
└── Standalone Book.epub
```

## Configuration

`novella.json` is read from the executable directory:

```json
{
  "port": 3000,
  "bind_address": "0.0.0.0",
  "library_dir": "library"
}
```

- `bind_address`: `"0.0.0.0"` or `"127.0.0.1"`
- `library_dir`: relative to the executable or an absolute path

## Building from Source

Requires [Odin](https://odin-lang.org/) (nightly/master) and a C compiler for SQLite.

### Windows (MSVC)

```bat
sqlite3\build.bat
build.bat release
```

Outputs `build\novella.exe`. Other modes: `debug`, `console`, `test`.

### Linux / macOS

```sh
cd sqlite3 && sh ./build.sh && cd ..
odin build src -out:novella -o:speed
./novella --server
```

## License

Released into the public domain under [The Unlicense](LICENSE).
