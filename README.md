<p align="center">
  <img src="launcher/Icon.svg" alt="PoE 2 Gamepad" width="124" height="124">
</p>
<h1 align="center">PoE 2 Gamepad</h1>
<p align="center"><strong>Play the standalone Mac client with a controller.</strong><br>
Apple Silicon · Path of Exile 2 build 334252 · One active gamepad</p>

> [!WARNING]
> **Unofficial third-party extension.** Grinding Gear Games (GGG) has not approved this extension. It loads code inside the game and may violate the [Terms of Use](https://www.pathofexile.com/legal/terms-of-use-and-privacy-policy). [GGG warns of immediate account termination](https://www.pathofexile.com/developer/docs) for executables that interact with the game or its files. Use at your own risk.

PoE 2 Gamepad connects Apple's GameController framework to the game's controller interface. It enables the **Controller** input choice, controller HUD, radial menus and button prompts. There is no keyboard emulation, Steam dependency, driver or background service. This is an interim project while we wait for native Mac support.

<p align="center"><a href="https://github.com/zees-dev/poe2-mac-gamepad/releases/latest"><strong>Latest release</strong></a> · <a href="docs/releases.md#verify-a-download">Verify the download</a> · <a href="#in-the-game">Watch the demos</a> · <a href="#how-it-works">Architecture</a></p>

## Getting started

The launcher requires macOS 13+ on Apple Silicon. The standalone game must already be installed and able to run. Steam and other game builds are unsupported.

1. Review the warning and [verify the ZIP](docs/releases.md#verify-a-download) before opening it. Current builds are ad hoc signed. macOS may block a downloaded copy because the app has no Developer ID signature or Apple notarization.
2. Quit the game, unzip the download and open **PoE 2 Gamepad.app**. The default location is `~/Library/Application Support/Path of Exile 2/Path of Exile 2.app`. For a custom install use **Choose…** or enter the full path to the app or its folder. The copy in Applications may be the bootstrapper.
3. Click **Play** with or without a controller. The launcher remembers the location after a successful start. Leave **Open the game directly next time** checked for one-click startup. Hold **Option** while opening the launcher to return to setup.
4. Connect a controller, then select **Options → Input → Controller**. With **Auto Input Method Detection** on, press Menu or move a stick deliberately. Keep the prompt style on Auto.

<p align="center"><img src="docs/assets/screenshots/launcher.png" alt="The native launcher finds the supported client and enables Play with no controller connected" width="544"></p>

**Prefer keyboard input?** Choosing Click to Move or WASD explicitly blocks pad actions until you select Controller or restart, even if you plug in later. Cancelling an edit can restore the earlier keyboard layout while leaving the lock in place. Open the regular game app to play without this extension.

## How it works

### 1 · At launch

[Game.m](launcher/Game.m) checks the launcher, bundled library, game's signing identity, build and executable SHA-256. It starts the verified executable in the installation folder. The child receives `DYLD_INSERT_LIBRARIES` pointing to the bundled library. Apple's dynamic loader maps it into that one process. The launcher quits. The extension runs until the game closes.

![Launch diagram showing the signed files on disk, the child environment, and the library loaded in the game process](docs/assets/architecture/launch.svg)

The launcher does not patch, copy or re-sign the installed game. It stores the selected path and direct-launch preference locally. It never asks for your game login. **The library is in-process code with the game's access**, so review the source and verify the release before trusting it.

### 2 · During play

[Bridge.m](src/Bridge.m) checks the running image and wraps the client's frame update. [Pad.m](src/Pad.m) samples the active extended gamepad. [Client.c](src/Client.c) maps it to 16 button bits, two sticks and two triggers. [Backend.c](src/Backend.c) supplies that same device's state and prompt family to the existing provider.

![Input diagram showing focus and keyboard lock, Apple controller samples, provider callbacks and the native input picker, prompts and actions](docs/assets/architecture/input.svg)

The Mac client treats the menu input mode and in-game HUD layout separately. [Settings.c](src/Settings.c) adds Controller to the native picker and requests the game's own layout and handlers when a switch is safe. It keeps the current controller HUD alive while an overlay depends on it. The game draws its own prompts. There are no replacement icons for individual screens.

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
- An update to the game can change the controller interface. The launcher rejects unverified builds. Use the regular game app until the new version has been checked. Changing the hash alone is unsafe.

## Build from source

Use an Apple Silicon Mac with Xcode. From the project root run

```sh
make -j4 check
make package
```

The app and ZIP are in `dist/`. The tests cover Apple snapshots, focus, hotplug, mapping, provider callbacks, HUD transitions, launcher validation, setup and release tags. Checks requiring a local game installation are skipped when it is absent. `make monitor` samples a controller for 30 seconds. Developers can run `./play` after `make` for the default installation.

[Release and verification guide](docs/releases.md) · [Release workflow](.github/workflows/release.yml) · [Repository release skill](.agents/skills/poe2-release/SKILL.md)

Path of Exile 2 and the game visuals in these captures belong to their respective rights holders. No game client, asset archive or game artwork is bundled in the launcher.
