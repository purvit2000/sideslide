# SideSlide

**Hold Command, slide a finger on your Mac's trackpad, and change brightness or volume.** SideSlide is a tiny native background utility with no window and no menu bar icon.

![Hold Command and slide: the left third of the trackpad changes brightness, the right third changes volume](docs/hero.svg)

## Gestures

Hold either Command key, then slide **one finger** up or down.

| Where | What it does |
|---|---|
| Left third | Display brightness |
| Right third | Volume |
| Middle third | Nothing; the pointer moves as usual |

The pointer stays still while you slide, and macOS shows its standard brightness or volume slider. About 7 cm of travel covers the full range.

Sideways movement, two-finger scrolling, dragging, and combinations such as Command-Shift are left alone.

## Install

You need Apple's command line tools (`xcode-select --install`).

```bash
git clone https://github.com/purvit2000/sideslide.git
cd sideslide
make install
```

Then turn on **sideslide** in **System Settings → Privacy & Security → Accessibility**. It starts right away and at every login.

Without that permission, sliding still changes the levels, but the macOS sliders don't appear.

## How it works

![SideSlide sleeps until Command is pressed, reads one sliding finger, sends brightness or volume keys, and macOS shows its slider](docs/how-it-works.svg)

SideSlide only reads the trackpad while Command is held on its own. The rest of the time it is asleep.

| Measured on an M2 MacBook Air | |
|---|---|
| CPU when idle | 0.0% |
| Memory | about 4.5 MB |
| CPU time per Command press | about 2 ms |

## Privacy

- It listens for modifier keys (Command, Shift and so on), never for what you type.
- It makes no network connections and stores nothing.
- It uses Accessibility only to send the four brightness and volume keys. macOS shows its sliders in response to those keys, and doesn't let other apps ask for them directly.

## Adjust the feel

Edit the values at the top of [`main.m`](main.m), then run `make install` again.

| Setting | Default | Meaning |
|---|---|---|
| `SIDE_WIDTH` | `0.33` | Share of the trackpad's width used by each side |
| `FULL_RANGE_MM` | `70` | Finger travel from 0 to 100%, in mm |
| `START_MM` | `2.5` | Movement needed before a slide starts, in mm |

macOS may ask you to approve Accessibility again after a rebuild. If the switch is already on but the sliders don't appear, remove sideslide from the list and add it back.

## Commands

| Command | What it does |
|---|---|
| `make install` | Build, install and start |
| `make stop` | Stop, and stay off at login |
| `make test` | Run the gesture tests, which change no real settings |

To uninstall, run `make stop`, then delete `~/Library/Application Support/SideSlide` and `~/Library/LaunchAgents/com.sideslide.agent.plist`.

## Compatibility

Built and tested on macOS 27 with a MacBook Air's built-in trackpad. The code also looks for external Magic Trackpads, but that is untested.

macOS has no public API for raw trackpad touches or display brightness, so SideSlide uses two private Apple frameworks, `MultitouchSupport` and `DisplayServices`. A macOS update could break it, and it can't be distributed on the Mac App Store.

## License

[MIT](LICENSE)
