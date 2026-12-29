<p align="center">
  <img src="docs/assets/gamepad.png" alt="PoE 2 Gamepad" width="152" height="152">
</p>
<h1 align="center">PoE 2 Gamepad</h1>
<p align="center"><strong>Interim controller support for the Path of Exile 2 Mac client</strong><br>
Apple Silicon · macOS 13+ · Native client</p>

> [!WARNING]
> **Unofficial third-party extension.** Grinding Gear Games (GGG) has not approved this extension. It loads code inside the game and may violate the [Terms of Use](https://www.pathofexile.com/legal/terms-of-use-and-privacy-policy). [GGG warns of immediate account termination](https://www.pathofexile.com/developer/docs) for executables that interact with the game or its files. Use at your own risk.

PoE 2 Gamepad enables the controller support already built into Path of Exile 2 on Mac. The add-on runs until you quit the game and **leaves your game files untouched.**

<p align="center"><a href="https://github.com/zees-dev/poe2-mac-gamepad/releases/latest"><strong>Latest release</strong></a> · <a href="#getting-started">Setup</a> · <a href="#how-it-works">How it works</a> · <a href="#in-the-game">Watch the demos</a> · <a href="#controllers">Controllers</a></p>

## Getting started

Install the native Mac client from Grinding Gear Games. The Steam version is unsupported.

Quit the game and open the `.dmg` from the [latest release](https://github.com/zees-dev/poe2-mac-gamepad/releases/latest). Drag **PoE 2 Gamepad** to **Applications**, then eject the disk image. For v0.3.0 and earlier, unzip the download and drag the app to **Applications**.

1. Open **PoE 2 Gamepad** from **Applications**. macOS may block the app because it lacks Developer ID signing and Apple notarization.
2. The launcher looks in `~/Library/Application Support/Path of Exile 2/`. For a custom installation, click **Choose…** or enter the path to the game or its folder.
3. Click **Play**. You can connect a controller before or after launch.
4. In **Options → Input**, choose **Controller** and leave button prompts on **Auto**.

With **Auto Input Method Detection** on, a button press or firm stick movement switches to Controller. Press a key to return to your last keyboard mode when the game allows it. Turn detection off to keep your manual choice.

<p align="center"><img src="docs/assets/screenshots/launcher.webp" alt="The launcher shows the game location, a Ready to play status and an enabled Play button with no controller connected" width="640"></p>

The launcher remembers your game location after a successful start. Leave **Open the game directly next time** checked to skip setup. Hold **Option** while opening the launcher to change settings.

## How it works

### One game, two ways to open it

Open **Path of Exile 2** to play as usual. Open **PoE 2 Gamepad** to play the same game with the controller add-on loaded for that session.

![Opening Path of Exile 2 starts the game alone. Opening PoE 2 Gamepad loads the controller add-on inside the same game for that session. Your installed game files stay unchanged.](docs/assets/architecture/launch.svg)

### From launch to controller input

![PoE 2 Gamepad verifies and starts the native game. For this session only, macOS loads PoE2Gamepad.dylib from the launcher's Contents/Frameworks folder into the game process. Each frame, the add-on reads the controller and maps its inputs. The game applies your bindings and draws its menus, skill bar and prompts.](docs/assets/architecture/input.svg)

### How the library loads

[The launcher](launcher/Game.m) checks the game’s signature and Apple Silicon support, then starts its original executable directly through macOS (`NSTask`). It sets `DYLD_INSERT_LIBRARIES` for that launch only. This tells macOS to load `Contents/Frameworks/PoE2Gamepad.dylib` from the launcher into the game. The launcher then quits. It never asks for your login or installs a background service.

The packaged app uses no shell. For the default installation, developers can run `make && ./play` from the project root. The [play script](play) sets `$lib` to the library you built and `$exe` to the verified game executable. It changes to the game’s installation folder and runs this command.

```sh
DYLD_INSERT_LIBRARIES="$lib" exec "$exe"
```

The [Mac adapter](src/Pad.m) reads every connected controller through Apple’s Game Controller framework, latches brief button taps between frames, and applies the game’s player lightbar colors. The [keyboard listener](src/Bridge.m) only notes that you pressed a key in the game window. It never records which key or sends keystrokes. The Rust core [tracks connected controller seats](src/pad.rs), [publishes lock-free snapshots and per-controller prompts to the game](src/provider.rs) and [asks the game to switch layouts](src/settings.rs).

### Updates and removal

Update the game through the official launcher as usual. The add-on finds the game’s controller interfaces at launch. If an update moves them, controller support can keep working. If it can’t identify them safely, the game opens with its normal controls. To update or remove the add-on, quit the game and replace or delete **PoE 2 Gamepad.app**. The game saves progress, settings and button assignments as usual.

## In the game

These silent clips show the native Mac client with simulated Xbox and DualShock 4 input. Identifying text is masked. Select a screenshot to watch the clip.

| DualShock 4 · Hold Options | Xbox · Hold View |
| --- | --- |
| [![DualShock controller wheel with Options selected](docs/assets/screenshots/ds4-wheel.webp)](docs/assets/video/ds4-options-wheel.mp4) | [![Xbox controller wheel with Skills selected](docs/assets/screenshots/xbox-wheel.webp)](docs/assets/video/xbox-inventory.mp4) |
| [13 s · Point the stick and release to open the game menu](docs/assets/video/ds4-options-wheel.mp4) | [16 s · Open Inventory, inspect an item and switch to Skills](docs/assets/video/xbox-inventory.mp4) |

### Choosing an input method

[![Input tab showing Click to Move, WASD and Controller in the open dropdown, beside the game world](docs/assets/screenshots/xbox-input.webp)](docs/assets/video/xbox-input-settings.mp4)

[16 s · Move between Options tabs with the bumpers and choose Controller](docs/assets/video/xbox-input-settings.mp4)

### One skill, two controller layouts

Compare the shoulder buttons at the top and the action legend at the bottom. The same skill is selected in both screenshots.

| DualShock 4 · L1 / R1, ✕ and □ | Xbox · LB / RB, A and X |
| --- | --- |
| [![PlayStation prompts for the selected skill](docs/assets/screenshots/ds4-skill.webp)](docs/assets/video/ds4-skill-details.mp4) | [![Xbox prompts for the same skill](docs/assets/screenshots/xbox-skill.webp)](docs/assets/video/xbox-bindings.mp4) |
| [15 s · Move through support sockets and hold Cross for advanced information](docs/assets/video/ds4-skill-details.mp4) | [10 s · Open the binding screen with Y and navigate the slot choices](docs/assets/video/xbox-bindings.mp4) |

<details>
<summary>More full-size captures of Inventory, skill details and the pause menu</summary>

![Inventory with an uncut skill gem highlighted and the action prompt visible](docs/assets/screenshots/ds4-inventory.webp)
![Advanced skill information with the full equipment grid](docs/assets/screenshots/ds4-advanced.webp)
![Game menu over the live controller HUD](docs/assets/screenshots/ds4-pause.webp)
</details>

## Controllers

We tested one physical controller in several modes and simulated additional controller profiles.

| Apple controller profile | Prompts the game shows |
| --- | --- |
| DualShock 4 | PlayStation |
| DualSense | PlayStation |
| Xbox | Xbox |
| Switch Pro | Xbox layout |
| Generic Bluetooth | Xbox layout |

**Vibration** is experimental. The game chooses the effects and applies your settings in **Options → Input** for each player independently. The [add-on](src/haptics.rs) translates the game’s own vibration patterns for [compatible Mac controllers](src/Haptics.m). Effects requested in keyboard mode or while the game is in the background are skipped. We measured physical vibration from the add-on on one controller in DualShock 4 mode, outside the game. The feel during play and Windows parity remain unverified.

**Local co-op (P1 and P2):** Connect two or more controllers of any supported type (for example DualSense and Xbox together). On Character Select, press any button on an unassigned controller to join as **P2** with its own prompts, independent Core Haptics and player lightbar color (gold for P1, cyan for P2 on supported pads). Keyboard return pauses while P2 is joined and resumes automatically once the game returns to solo play.

### Known limits

- Disconnecting the active controller during play can return you to login if no other unassigned pad is available. With detection on in solo play, press a key. Otherwise, select **WASD** or **Click to Move**. Wait for the keyboard layout before disconnecting.
- Open menus can retain the previous button prompts until refreshed.
- We confirmed bound skills and Dodge Roll in an earlier gameplay test with a GameSir Tarantula Pro in DualShock 4 mode. Local co-op join, mixed prompts, player lightbars and KBM return were verified live on Character Select with simulated DualSense, Xbox and DualShock 4 controllers; physical two-controller combat and dual-pad vibration remain unverified.
- Two test sessions crashed on exit after visiting Credits. The cause is unknown.

## Build from source

Use an Apple Silicon Mac with Xcode and stable Rust (tested with 1.91.1). No third-party crates are required.

Make runs Cargo for the Rust core and Xcode’s tools for the Objective-C launcher and adapters. It also signs and packages the app.

```sh
make -j4 check
make package
```

The app and DMG are in `dist/`. After a game update, run `make patch-check` to check your installation without starting the game. See [patch maintenance](docs/patches.md) for what this verifies.

[Release guide](docs/releases.md) · [Workflow](.github/workflows/release.yml) · [Release skill](.agents/skills/poe2-release/SKILL.md)

## License

[MIT](LICENSE). Path of Exile 2 and the game visuals in these captures belong to their respective rights holders. No game client, asset archive or game artwork is bundled in the launcher.
