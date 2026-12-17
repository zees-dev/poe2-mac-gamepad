# Checking a game update

Run `make patch-check` from this checkout. For a custom install use `make patch-check GAME_APP="/path/to/Path of Exile 2.app"`. This reads the game without opening it, signing in or changing any files in the installation.

The launcher checks the path, GGG signature and Apple Silicon support. The offline check also looks for the controller and vibration interfaces in the installed arm64 executable and runs simulated controller tests. A failure here never prevents the launcher from opening a verified game.

## Maintaining the add-on

[Bridge.m](../src/Bridge.m) checks the live Objective-C frame method and calls the Rust resolver before installing any hooks. [image.rs](../src/image.rs) reads Mach-O sections and function boundaries. It compares arm64 instruction patterns with branch targets and page-relative addresses masked so the linker can move code and data. [layout.rs](../src/layout.rs) follows calls and data references from unique matches, checks method tables and resolves the addresses for this process. These checks depend on the compiler’s output. Even a compatible change can require a new pattern.

If a required input match is missing or ambiguous, leave the client alone. If only vibration fails to match, keep input available. Never replace a native provider. [provider.rs](../src/provider.rs) rechecks the live device against the empty table before installing. [patch.rs](../src/patch.rs) holds object fields, calling conventions, input mapping and the Apple identifiers used to generate `.build/Patch.h`.

When a match fails, inspect the changed function, callers, field offsets and ownership before updating its pattern. Retest against prior layouts. The offline check cannot verify the live frame method, device ownership or gameplay.

Check keyboard return in [settings.rs](../src/settings.rs). The game checks whether it can switch and restores its last keyboard mode. Test both directions with **Auto Input Method Detection** on and off, including after manually choosing WASD.

The Mac preference reader always returns a keyboard layout. The game treats a mismatch with the controller HUD as an unfinished layout change and drops bound actions. [settings.rs](../src/settings.rs) temporarily clears the state’s preference pointer during the primary controller update. Retire this adjustment when the game uses the live layout.

Recheck these assumptions when changing the input path. Stop if ownership or scheduling changes.

- The player input job calls handler slot 20. The main thread and worker threads can run this same job on successive frames. A thread check here can let the skill bar highlight while the game drops the action. Preserve the two C++ header words and the other 39 slots. The only in-game state reader of `+0x4b0` found in the controller call graph was the layout check, which accepts a missing preference. The handler reads bindings separately at `+0x3e0`.
- The job loops over the player handlers in order. The main thread waits for frame jobs before returning to AppKit. The keyboard and mouse listener requires a valid pointer. AppKit dispatches those events synchronously through the state’s window handler, UI and world signal. Keep this path, state transitions and the layout tick outside the controller call. We found no competing reader in the neighboring input jobs. Static analysis cannot resolve every indirect call.

Run the installed callback on both the installing thread and a worker in tests. Check that the preference is restored after each call. A test that calls only `controller_frame` misses checks in the callback itself.

In an authorized gameplay session, have the player test Dodge Roll while moving, an assigned skill on each usable bar, interaction, and the shoulder and trigger bindings. Confirm the character acts or a resource changes. A highlighted slot, working inventory or flask use alone cannot prove skill execution. Repeat after a zone change and a keyboard round trip. Record the physical profile separately from simulated coverage.

For [vibration](../src/haptics.rs), verify the listener owner, vacant output slot, device callbacks, gain and teardown. The game indexes three health effects directly. Confirm the order for heartbeat, medium hit and big hit. All other effects arrive through the same output without a name list. Recheck the table layout, asset reader, allocator pairing and [waveform channels](../src/wave.rs). Keep any native output intact.

Replay the effect table with a recording device in Options. Check both handles, default output, loop updates and stops, the game’s category settings and clean shutdown. Test live gameplay and physical vibration separately.

Before claiming gameplay support, confirm the input picker, prompts, gameplay HUD, pause menu and keyboard return in an authorized session.
