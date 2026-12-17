//! Only the main-thread update and the picker listener change session state.
use crate::layout::Layout;
use crate::{
    haptics, pad,
    patch::*,
    provider::{self, Frame},
    settings::{self, Settings},
    CHOICE,
};
use std::{
    io::{stderr, Write},
    sync::atomic::{AtomicU8, Ordering},
};

// Bound only after the native adapter verifies the arm64 image and entry point.
// The slot manager is owned by the game. Never retain returned settings objects.
struct Game {
    players: usize,
    mode: extern "C" fn() -> i32,
    set: extern "C" fn(i32),
    assigned: extern "C" fn(usize, usize) -> u64,
    assign: extern "C" fn(usize, usize, u64) -> bool,
    settings: extern "C" fn() -> usize,
    auto: extern "C" fn(usize) -> bool,
}

impl Game {
    unsafe fn bind(image: &Layout) -> Self {
        // SAFETY: this private constructor pairs each verified image address
        // with the corresponding C ABI function type for the process lifetime.
        unsafe {
            use std::mem::transmute;
            Self {
                players: image.players,
                mode: transmute::<usize, extern "C" fn() -> i32>(image.current_mode),
                set: transmute::<usize, extern "C" fn(i32)>(image.set_mode),
                assigned: transmute::<usize, extern "C" fn(usize, usize) -> u64>(image.assigned),
                assign: transmute::<usize, extern "C" fn(usize, usize, u64) -> bool>(image.assign),
                settings: transmute::<usize, extern "C" fn() -> usize>(image.settings),
                auto: transmute::<usize, extern "C" fn(usize) -> bool>(image.auto_switch),
            }
        }
    }

    fn set_mode(&self, mode: i32) {
        (self.set)(mode);
        let _ = writeln!(stderr(), "[poe2-gamepad] input mode={}", (self.mode)());
    }

    fn select(&self, mut mode: i32, fallback: i32, device: u32) {
        if !matches!(mode, MOUSE | WASD | CONTROLLER) {
            return;
        }
        let players = self.players;
        let slot = (self.assigned)(players, PLAYER);
        if slot & PRESENT == 0 || slot as u32 != device {
            // Repeating Controller would leave the previous pad's prompts live.
            if mode == CONTROLLER && slot & PRESENT != 0 && fallback != 0 {
                if !(self.assign)(players, PLAYER, 0) {
                    return;
                }
                self.set_mode(fallback);
                mode = (self.mode)();
            }
            if !(self.assign)(players, PLAYER, PRESENT | u64::from(device)) {
                return;
            }
        }
        if mode != CONTROLLER {
            self.set_mode(CONTROLLER);
        }
    }
}

// The Mac client handles keyboard return but cannot select a controller on its own.
fn wants_pad(choice: i32, mode: i32, prev: Frame, now: Frame, auto: impl FnOnce() -> bool) -> bool {
    now.device != 0
        && (choice == CONTROLLER
            || (mode == CONTROLLER && now.device != prev.device)
            || (mode != CONTROLLER && now.activated(prev) && auto()))
}

#[derive(Default)]
pub(crate) struct Session {
    installed: Option<Game>,
    stopped: bool,
    last_keyboard: i32,
    previous: Frame,
    settings: Settings,
    pub(crate) haptics: haptics::Output,
}

impl Session {
    pub(crate) unsafe fn tick(&mut self, image: &Layout, focused: bool, key_pressed: bool) {
        // SAFETY: the two initialization bytes are in the verified image.
        // Acquire pairs with the client's publication of the managers.
        let ready = |offset: usize| unsafe {
            AtomicU8::from_ptr(offset as *mut u8).load(Ordering::Acquire) & READY != 0
        };
        if self.stopped || !ready(image.manager_ready) {
            return;
        }
        if self.installed.is_none() {
            // SAFETY: the image was verified and the manager is initialized.
            if !unsafe { provider::install(image) } {
                self.stopped = true;
                let _ = writeln!(
                    stderr(),
                    "[poe2-gamepad] unexpected gamepad provider, leaving client alone"
                );
                return;
            }
            self.installed = Some(unsafe { Game::bind(image) });
            let _ = writeln!(stderr(), "[poe2-gamepad] native input provider ready");
        }
        let Some(game) = &self.installed else { return };
        let choice = CHOICE.swap(0, Ordering::AcqRel);
        let mode = (game.mode)();
        if matches!(mode, MOUSE | WASD) {
            self.last_keyboard = mode;
        }
        let state = pad::poll(focused, choice == CONTROLLER && mode != CONTROLLER);
        let now = Frame::from(state);
        provider::publish(now);
        if now.device != self.previous.device {
            let status = if state.connected {
                "connected"
            } else {
                "disconnected"
            };
            let family = state.family;
            let _ = writeln!(stderr(), "[poe2-gamepad] {status}, family={family}");
        }
        if ready(image.players_ready) {
            let auto = || (game.auto)((game.settings)());
            if matches!(choice, MOUSE | WASD) {
                (game.assign)(image.players, PLAYER, 0);
                game.set_mode(choice);
            } else if wants_pad(choice, mode, self.previous, now, auto) {
                game.select(mode, self.last_keyboard, now.device);
            } else if focused && key_pressed && mode == CONTROLLER && choice == 0 {
                // SAFETY: verified image, main thread, both managers ready.
                unsafe { settings::return_to_keyboard(image) };
            }
            // SAFETY: both managers are ready. UI objects are used only on this tick.
            unsafe {
                let mode = (game.mode)();
                self.settings.sync(image, mode, now.device);
                let active = focused && mode == CONTROLLER && state.connected && {
                    let slot = (game.assigned)(image.players, PLAYER);
                    slot & PRESENT != 0 && slot as u32 == now.device
                };
                self.haptics.sync(image, active);
            }
        }
        self.previous = now;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fresh_pad_input_follows_auto_detection() {
        let pad = |buttons| {
            Frame::from(pad::PadState {
                connected: true,
                buttons,
                ..Default::default()
            })
        };
        let (idle, press) = (pad(0), pad(1));
        assert!(!wants_pad(0, WASD, press, press, || true));
        assert!(wants_pad(0, WASD, idle, press, || true));
        assert!(!wants_pad(0, MOUSE, idle, press, || false));
        assert!(wants_pad(CONTROLLER, MOUSE, idle, press, || false));
        assert!(wants_pad(0, CONTROLLER, Frame::default(), press, || false));
        assert!(!wants_pad(0, CONTROLLER, idle, press, || true));
    }
}
