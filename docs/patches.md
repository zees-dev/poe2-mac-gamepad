# Checking a game update

Run `make patch-check` from this checkout. For a custom install use `make patch-check GAME_APP="/path/to/Path of Exile 2.app"`. This reads the game without opening it, signing in or changing any files in the installation.

- **Verified known build** means the native Mac client’s identity, developer signature, build, executable hash and arm64 UUID match. The command then runs the simulated controller smoke tests.
- **Incompatible or unverified** means stop and use the official launcher. A changed executable, bad signature or the updater in Applications can cause this.
- **Missing** means the game was not found. Check the installation or pass its folder.

## Maintaining the add-on

[**src/patch.rs**](../src/patch.rs) is the source of truth. Edit the game identity, frame method, provider table, input mapping, player and mode values, HUD and picker fields and native layouts there. Make generates `.build/Patch.h` for Objective-C and packaging. Never edit the generated copy.

For a new signed client, verify each address, call signature, layout and callback slot against that version before changing the identity. Check [game.rs](../src/game.rs), [provider.rs](../src/provider.rs) and [settings.rs](../src/settings.rs) if the ABI changed. The native bridge checks the loaded image and update method, and Rust checks the original provider table before switching it.

Check the client object, its method table and the keyboard return method in `src/patch.rs`. The game checks whether it can switch and restores its last keyboard mode. Test both directions with **Auto Input Method Detection** on and off, including after manually choosing WASD.

On build 334252 the Mac preference reader always returns a keyboard layout. The game treats a mismatch with the controller HUD as an unfinished layout change and drops bound actions. [settings.rs](../src/settings.rs) temporarily clears the state’s preference pointer during the primary controller update. Retire this adjustment when the game uses the live layout.

Recheck these image offsets on each build. Stop if ownership or scheduling changes.

- The main-thread player input job (`0x1a38100`) calls handler slot 20 (`0x83d338`). Preserve the two C++ header words and the other 39 slots. The only in-game state reader of `+0x4b0` found in the controller call graph was the layout check (`0x193f5a0`), which accepts a missing preference. The handler reads bindings separately at `+0x3e0`.
- The keyboard and mouse listener (`0x193ee74`) requires a valid pointer. AppKit dispatches those events synchronously through the state’s window handler (`0x1945278`), UI (`0x392bcf0`) and world signal (`0x1e06590`). Keep this path, state transitions and the layout tick (`0x19414e0`) outside the controller call. We found no competing reader in the neighboring input jobs. Static analysis cannot resolve every indirect call.

In an authorized gameplay session, have the player test Dodge Roll while moving, an assigned skill on each usable bar, interaction, and the shoulder and trigger bindings. Confirm the character acts or a resource changes. A highlighted slot, working inventory or flask use alone cannot prove skill execution. Repeat after a zone change and a keyboard round trip. Record the physical profile separately from simulated coverage.

For [vibration](../src/haptics.rs), verify the listener owner, vacant output slot, device callbacks, gain and teardown. The game indexes three health effects directly. Confirm the order for heartbeat, medium hit and big hit. All other effects arrive through the same output without a name list. Recheck the table layout, asset reader, allocator pairing and [waveform channels](../src/wave.rs). Keep any native output intact.

Replay the effect table with a recording device in Options. Check both handles, default output, loop updates and stops, the game’s category settings and clean shutdown. Test live gameplay and physical vibration separately.

A matching hash alone cannot validate those assumptions. Even a passing offline check cannot prove that the new game handles input correctly. Before declaring support, confirm the input picker, prompts, gameplay HUD, pause menu and keyboard return in an authorized session. Keep unknown versions blocked until verified.
