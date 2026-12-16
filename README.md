<p align="center">
  <img src="docs/assets/gamepad.png" alt="PoE 2 Gamepad" width="152" height="152">
</p>
<h1 align="center">PoE 2 Gamepad</h1>
<p align="center"><strong>Play the standalone Mac client with a controller.</strong><br>
Apple Silicon · Path of Exile 2 build 334252 · One active gamepad</p>

> [!WARNING]
> **Unofficial third-party extension.** Grinding Gear Games (GGG) has not approved this extension. It loads code inside the game and may violate the [Terms of Use](https://www.pathofexile.com/legal/terms-of-use-and-privacy-policy). [GGG warns of immediate account termination](https://www.pathofexile.com/developer/docs) for executables that interact with the game or its files. Use at your own risk.

PoE 2 Gamepad opens the standalone Mac game you already have and adds controller support for that session. You can use the game’s own menus, skill bar and button prompts. **The add-on never patches or replaces your installed game files.**

<p align="center"><a href="https://github.com/zees-dev/poe2-mac-gamepad/releases/latest"><strong>Latest release</strong></a> · <a href="docs/releases.md#verify-a-download">Verify the download</a> · <a href="#in-the-game">Watch the demos</a> · <a href="#how-it-works">How it works</a></p>

## Getting started

The launcher requires macOS 13+ on Apple Silicon. The standalone game must already be installed and able to run. Steam and other game builds are unsupported.

1. Review the warning and [verify the ZIP](docs/releases.md#verify-a-download) before opening it. Current builds are ad hoc signed. macOS may block a downloaded copy because the app has no Developer ID signature or Apple notarization.
2. Quit the game, unzip the download and open **PoE 2 Gamepad.app**. The default location is `~/Library/Application Support/Path of Exile 2/Path of Exile 2.app`. For a custom install use **Choose…** or enter the full path to the app or its folder. The copy in Applications may be the official launcher. PoE 2 Gamepad calls it the “bootstrapper”.
3. Click **Play** with or without a controller. The launcher remembers the location after a successful start. Leave **Open the game directly next time** checked for one-click startup. Hold **Option** while opening the launcher to return to setup.
4. Connect a controller, then select **Options → Input → Controller**. With **Auto Input Method Detection** on, press Menu or move a stick deliberately. Keep the prompt style on Auto.

<p align="center"><img src="docs/assets/screenshots/launcher.png" alt="The native launcher finds the supported client and enables Play with no controller connected" width="640"></p>

**Prefer keyboard input?** Choosing Click to Move or WASD explicitly blocks pad actions until you select Controller or restart, even if you plug in later. Cancelling an edit can restore the earlier keyboard layout while leaving the lock in place. Open the regular game app to play without this extension.

## How it works

### One game, two ways to open it

Open **Path of Exile 2** as usual to play without the add-on. Open **PoE 2 Gamepad** to play with a controller. Both start the same game on your Mac.

![Opening Path of Exile 2 starts the game alone. Opening PoE 2 Gamepad loads the controller add-on inside the same game for that session. Neither choice patches the installed game.](docs/assets/architecture/launch.svg)

PoE 2 Gamepad checks your game version, then asks macOS to load a small controller add-on **inside the game as it starts**. The Gamepad launcher closes right away. The add-on stops when you quit the game. There’s no extra driver or background service to install.

### What changes while you play?

The **add-on** makes **Controller** available under **Options → Input** and passes your button presses and stick movements to the game. **Path of Exile 2** decides what each action does and shows its own menus, skill bar and button prompts.

![PoE 2 Gamepad passes controller input to Path of Exile 2. The game works without the add-on. The two apps update separately, though the add-on must support your game version.](docs/assets/architecture/input.svg)

For example, hold **Options** on a DualShock 4 or **View** on an Xbox controller. Point the right stick at **Inventory**, then release the button to open it. You can [watch this in the game](#in-the-game).

**What gets saved?** The launcher remembers your game location and startup choice. The game can still save progress, settings and button assignments as usual. To play without the add-on next time, just open Path of Exile 2 directly.

### Can I update them separately?

Yes. **Updating one app leaves the other app’s files alone.**

- **Updating the game?** Use the official launcher as usual. If the new version isn’t supported yet, PoE 2 Gamepad won’t start it. You can still play through the official launcher while you wait for a compatible add-on.
- **Updating or removing the add-on?** Quit the game, then replace or remove **PoE 2 Gamepad.app**. Your game stays installed and ready to play. There’s no patch to undo.

### How the library loads

The standalone Mac game already contains the controller menus, skill bar, button symbols and code that handles controller actions. In build 334252, the game doesn’t pick up a controller from macOS. **Options → Input** normally offers only **Click to Move** and **WASD**.

When you click **Play**, [the launcher](launcher/Game.m) checks the game’s signature, version and file hash. It starts the original executable directly through macOS (`NSTask`), with the game’s installation folder as the working directory. It removes inherited `DYLD_*` settings and sets `DYLD_INSERT_LIBRARIES` for this launch only. That tells macOS to load `Contents/Frameworks/PoE2Gamepad.dylib` from the Gamepad app into the game at startup. The launcher never asks for your game login. The library runs with the game’s access, so review the source and verify the download before using it.

**From a source checkout**, run `make && ./play` for the default installation. The app doesn’t run a shell command. The [`play` script](play) uses the local build of the same library and ends with this command after its checks.

```sh
DYLD_INSERT_LIBRARIES="$lib" exec "$PWD/Path of Exile 2.app/Contents/MacOS/Path of Exile 2"
```

Here `$lib` is the full path to `.build/PoE2Gamepad.dylib` in the checkout, and `$PWD` is the game’s installation folder.

While the game runs, [the add-on](src/Bridge.m) changes how it checks for controller input in memory. It reads [Apple’s GameController input](src/Pad.m), [translates it](src/Client.c) and [passes it to the game](src/Backend.c). It also [enables the Controller choice and in-game layout](src/Settings.c). The game handles the rest, without simulated keystrokes. A new game build may change how these parts fit together, so changing the expected hash alone is unsafe.

## In the game

These are captures of the **real standalone Mac client**, signed in with a new-league character in the Ardura Caravan. The demo driver fed simulated Apple Xbox and DualShock 4 profiles through a private test build. It is excluded from the release. The full game view is preserved, with identifying text masked. The videos are silent. Select a screenshot to open its clip.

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

## Controller coverage

The active Apple profile determines what the game receives. Hardware tests used a GameSir Tarantula Pro. A writable profile copy allowed each button and axis to be checked separately from physical button presses.

| Profile | Game prompts | Evidence |
| --- | --- | --- |
| DualShock 4 over Bluetooth | PlayStation | Physical Menu and D-pad navigation. Profile copies and simulation covered all 16 controls, sticks and triggers. Touchpad click shares View. |
| Xbox / XInput | Xbox | Simulated Xbox profile, 16 controls and both sticks. Physical Xbox hardware remains unverified. |
| DualSense | PlayStation | Simulated profile and prompt change. |
| Switch Pro over Bluetooth or USB | Xbox layout | Connected profiles and copies, 16 controls and both sticks. Digital triggers. |
| Generic Bluetooth HID | Xbox layout | Connected profile exposed 15 controls, with digital triggers and no View. |

**GameSir tip.** For Bluetooth DS4 mode, hold Home and the right face button (B on the Xbox layout) for two seconds, then pair in macOS. Use one connection at a time. The same controller can appear twice over USB and Bluetooth.

### Known limits

- Connecting after launch works. Losing the active pad during play returned the test client to login. Switch to keyboard input before disconnecting.
- Some already-open prompts can keep the previous art until the screen is rebuilt. A layout change can also reset menu focus. Very short presses between frames can be missed.
- Tests covered movement in town, both stick clicks, menu navigation and skill inspection. Combat, multiplayer and physical Xbox hardware have not been validated. The library does not provide vibration even where the game displays those settings.
- A development build crashed in the pause menu before the overlay lifetime fix. Repeated checks passed after the fix. Two earlier extended test sessions crashed on exit after visiting Credits. The cause of those exits remains unresolved.

## Build from source

Use an Apple Silicon Mac with Xcode. From the project root run

```sh
make -j4 check
make package
```

The app and ZIP are in `dist/`. The tests cover Apple snapshots, focus, hotplug, mapping, provider callbacks, HUD transitions, launcher validation, setup and release tags. Checks requiring a local game installation are skipped when it is absent. `make monitor` samples a controller for 30 seconds. Developers can run `./play` after `make` for the default installation.

[Release and verification guide](docs/releases.md) · [Release workflow](.github/workflows/release.yml) · [Repository release skill](.agents/skills/poe2-release/SKILL.md)

Path of Exile 2 and the game visuals in these captures belong to their respective rights holders. No game client, asset archive or game artwork is bundled in the launcher.
