<p align="center">
  <img src="docs/assets/gamepad.png" alt="PoE 2 Gamepad" width="152" height="152">
</p>
<h1 align="center">PoE 2 Gamepad</h1>
<p align="center"><strong>Interim controller support for the Path of Exile 2 Mac client</strong><br>
Apple Silicon · macOS 13+ · Standalone client</p>

> [!WARNING]
> **Unofficial third-party extension.** Grinding Gear Games (GGG) has not approved this extension. It loads code inside the game and may violate the [Terms of Use](https://www.pathofexile.com/legal/terms-of-use-and-privacy-policy). [GGG warns of immediate account termination](https://www.pathofexile.com/developer/docs) for executables that interact with the game or its files. Use at your own risk.

The standalone Mac version of Path of Exile 2 already contains controller menus, button prompts, a controller skill bar and the code that handles them. The missing piece is the connection to your controller. Even when macOS detects it, **Options → Input** only offers **Click to Move** and **WASD**.

PoE 2 Gamepad supplies that connection for one play session at a time. It reads your controller through macOS and passes your inputs to the game’s own code. The add-on runs in memory until you quit. **Your installed game files stay untouched.**

<p align="center"><a href="https://github.com/zees-dev/poe2-mac-gamepad/releases/latest"><strong>Latest release</strong></a> · <a href="#getting-started">Setup</a> · <a href="#how-it-works">How it works</a> · <a href="#in-the-game">Watch the demos</a> · <a href="#controllers">Controllers</a></p>

## Getting started

Install the standalone Mac game first. Each release supports a specific game version. The Steam version is unsupported.

1. Quit the game, unzip the [latest release](https://github.com/zees-dev/poe2-mac-gamepad/releases/latest) and open **PoE 2 Gamepad.app**. macOS may block the app because it lacks Developer ID signing and Apple notarization.
2. The launcher looks in `~/Library/Application Support/Path of Exile 2/`. For a custom installation, click **Choose…** or enter the path to the game or its folder.
3. Click **Play**. You can connect a controller before or after launch.
4. In the game, select **Options → Input → Controller**. Leave the button prompts on **Auto**.

<p align="center"><img src="docs/assets/screenshots/launcher.png" alt="The launcher shows the game location, a Ready to play status and an enabled Play button with no controller connected" width="640"></p>

The launcher remembers your game location after a successful start. Leave **Open the game directly next time** checked to skip setup. Hold **Option** while opening the launcher to change settings.

## How it works

### One game, two ways to open it

Open **Path of Exile 2** to play as usual. Open **PoE 2 Gamepad** to play the same game with the controller add-on loaded for that session.

![Opening Path of Exile 2 starts the game alone. Opening PoE 2 Gamepad loads the controller add-on inside the same game for that session. Your installed game files stay unchanged.](docs/assets/architecture/launch.svg)

### Who does what while you play

The **add-on** reads your buttons and sticks and switches on the controller layout. **Path of Exile 2** decides what every action does and draws its own menus, skill bar and prompts.

![PoE 2 Gamepad passes controller input to Path of Exile 2. The game works without the add-on. Updating one app leaves the other app’s files untouched, and a new game version may need a newer add-on.](docs/assets/architecture/input.svg)

### What happens when the game starts

[The launcher](launcher/Game.m) checks the game’s signature and version, then starts its original executable directly through macOS (`NSTask`). It sets `DYLD_INSERT_LIBRARIES` for that launch only. This tells macOS to load `Contents/Frameworks/PoE2Gamepad.dylib` from the launcher into the game. The launcher then quits. It never asks for your login or installs a background service.

The packaged app uses no shell. For the default installation, developers can run `make && ./play` from the project root. The [play script](play) sets `$lib` to the library you built and `$exe` to the verified game executable. It changes to the game’s installation folder and runs this command.

```sh
DYLD_INSERT_LIBRARIES="$lib" exec "$exe"
```

The library combines two parts. A small Objective-C adapter [reads your controller](src/Pad.m) through Apple’s Game Controller framework and [calls Rust each frame](src/Bridge.m). The Rust core [tracks the active pad](src/pad.rs), [passes input and button symbols to the game](src/provider.rs) and [enables the controller menu and layout](src/settings.rs). The game handles the actions without simulated keystrokes.

### Updates and removal

Update the game through the official launcher as usual. If the add-on doesn’t support the new version yet, you can still play through the official launcher. To update or remove the add-on, quit the game and replace or delete **PoE 2 Gamepad.app**. The game saves progress, settings and button assignments as usual.

## In the game

These silent clips show the standalone Mac game with simulated Xbox and DualShock 4 input. Identifying text is masked. Select a screenshot to watch the clip.

| DualShock 4 · Hold Options | Xbox · Hold View |
| --- | --- |
| [![DualShock controller wheel with Options selected](docs/assets/screenshots/ds4-wheel.jpg)](docs/assets/video/ds4-options-wheel.mp4) | [![Xbox controller wheel with Skills selected](docs/assets/screenshots/xbox-wheel.jpg)](docs/assets/video/xbox-inventory.mp4) |
| [13 s · Point the stick and release to open the game menu](docs/assets/video/ds4-options-wheel.mp4) | [16 s · Open Inventory, inspect an item and switch to Skills](docs/assets/video/xbox-inventory.mp4) |

### Choosing an input method

[![Input tab showing Click to Move, WASD and Controller in the open dropdown, beside the game world](docs/assets/screenshots/xbox-input.jpg)](docs/assets/video/xbox-input-settings.mp4)

[16 s · Move between Options tabs with the bumpers and choose Controller](docs/assets/video/xbox-input-settings.mp4)

### One skill, two controller layouts

Compare the shoulder buttons at the top and the action legend at the bottom. The same skill is selected in both screenshots.

| DualShock 4 · L1 / R1, ✕ and □ | Xbox · LB / RB, A and X |
| --- | --- |
| [![PlayStation prompts for the selected skill](docs/assets/screenshots/ds4-skill.jpg)](docs/assets/video/ds4-skill-details.mp4) | [![Xbox prompts for the same skill](docs/assets/screenshots/xbox-skill.jpg)](docs/assets/video/xbox-bindings.mp4) |
| [15 s · Move through support sockets and hold Cross for advanced information](docs/assets/video/ds4-skill-details.mp4) | [10 s · Open the binding screen with Y and navigate the slot choices](docs/assets/video/xbox-bindings.mp4) |

<details>
<summary>More full-size captures of Inventory, skill details and the pause menu</summary>

![Inventory with an uncut skill gem highlighted and the action prompt visible](docs/assets/screenshots/ds4-inventory.jpg)
![Advanced skill information with the full equipment grid](docs/assets/screenshots/ds4-advanced.jpg)
![Game menu over the live controller HUD](docs/assets/screenshots/ds4-pause.jpg)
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

**Can a second player join?** The game may show **Connect as P2**. The current add-on sends input from one controller at a time, so switching pads transfers control of the same player. Local co-op isn’t supported yet.

### Known limits

- Disconnecting the active controller during play can return you to login. Switch to keyboard input first. To resume, select **Controller** again or restart the game.
- Open menus can retain the previous button prompts until refreshed. Very short presses can be missed. Vibration is unavailable.
- Combat and physical Xbox hardware remain untested. Two test sessions crashed on exit after visiting Credits. The cause is unknown.

## Build from source

Use an Apple Silicon Mac with Xcode and stable Rust (tested with 1.91.1). The app uses the Rust standard library and Apple frameworks. No third-party crates are required.

```sh
make -j4 check
make package
```

The app and ZIP are in `dist/`. After a game update, run `make patch-check` to check your installation without starting the game. See [patch maintenance](docs/patches.md) for what this verifies.

[Release guide](docs/releases.md) · [Workflow](.github/workflows/release.yml) · [Release skill](.agents/skills/poe2-release/SKILL.md)

Path of Exile 2 and the game visuals in these captures belong to their respective rights holders. No game client, asset archive or game artwork is bundled in the launcher.
