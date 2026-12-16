//! Only the main-thread update and the picker listener change session state.
use crate::{
    pad,
    patch::*,
    provider::{self, Frame},
    settings::Settings,
    CHOICE,
};
use std::{
    io::Write,
    sync::atomic::{AtomicU8, Ordering},
};

// Bound only after the native adapter verifies the arm64 image and entry point.
// The slot manager is owned by the game. Never retain returned settings objects.
struct Game {
    base: usize,
    mode: extern "C" fn() -> i32,
    set: extern "C" fn(i32),
    assigned: extern "C" fn(usize, usize) -> u64,
    assign: extern "C" fn(usize, usize, u64) -> bool,
    settings: extern "C" fn() -> usize,
    auto: extern "C" fn(usize) -> bool,
}

impl Game {
    unsafe fn bind(base: usize) -> Self {
        // SAFETY: this private constructor pairs each verified image address
        // with the corresponding C ABI function type for the process lifetime.
        unsafe {
            use std::mem::transmute;
            Self {
                base,
                mode: transmute::<usize, extern "C" fn() -> i32>(base + CURRENT_MODE),
                set: transmute::<usize, extern "C" fn(i32)>(base + SET_MODE),
                assigned: transmute::<usize, extern "C" fn(usize, usize) -> u64>(base + ASSIGNED),
                assign: transmute::<usize, extern "C" fn(usize, usize, u64) -> bool>(base + ASSIGN),
                settings: transmute::<usize, extern "C" fn() -> usize>(base + SETTINGS),
                auto: transmute::<usize, extern "C" fn(usize) -> bool>(base + AUTO_SWITCH),
            }
        }
    }

    fn set_mode(&self, mode: i32) {
        (self.set)(mode);
        let _ = writeln!(
            std::io::stderr(),
            "[poe2-gamepad] input mode={}",
            (self.mode)()
        );
    }

    fn select(&self, mut mode: i32, fallback: i32, device: u32) {
        if !matches!(mode, MOUSE | WASD | CONTROLLER) {
            return;
        }
        let players = self.base + PLAYERS;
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

#[derive(Default)]
struct Input {
    keyboard_only: bool,
    last_keyboard: i32,
    previous: Frame,
}

impl Input {
    fn enabled(&mut self, choice: i32, mode: i32, focused: bool) -> bool {
        if choice != 0 {
            self.keyboard_only = choice != CONTROLLER;
        }
        if matches!(mode, MOUSE | WASD) {
            self.last_keyboard = mode;
        }
        focused && !self.keyboard_only
    }

    fn wants_pad(&self, now: Frame, choice: i32, mode: i32, auto: impl FnOnce() -> bool) -> bool {
        now.device != 0
            && !self.keyboard_only
            && (choice == CONTROLLER
                || (mode == CONTROLLER && now.device != self.previous.device)
                || (now.activated(self.previous) && auto()))
    }
}

#[derive(Default)]
pub(crate) struct Session {
    installed: Option<Game>,
    stopped: bool,
    input: Input,
    settings: Settings,
}

impl Session {
    pub(crate) unsafe fn tick(&mut self, base: usize, focused: bool) {
        // SAFETY: the two initialization bytes are in the verified image.
        // Acquire pairs with the client's publication of the managers.
        let ready = |offset: usize| unsafe {
            AtomicU8::from_ptr((base + offset) as *mut u8).load(Ordering::Acquire) & READY != 0
        };
        if self.stopped || !ready(MANAGER_READY) {
            return;
        }
        if self.installed.is_none() {
            // SAFETY: the image was verified and the manager is initialized.
            if !unsafe { provider::install(base) } {
                self.stopped = true;
                let _ = writeln!(
                    std::io::stderr(),
                    "[poe2-gamepad] unexpected gamepad provider, leaving client alone"
                );
                return;
            }
            self.installed = Some(unsafe { Game::bind(base) });
            let _ = writeln!(
                std::io::stderr(),
                "[poe2-gamepad] native input provider ready"
            );
        }
        let Some(game) = &self.installed else { return };
        let choice = CHOICE.swap(0, Ordering::AcqRel);
        let mode = (game.mode)();
        let state = pad::poll(self.input.enabled(choice, mode, focused));
        let now = Frame::from(state);
        provider::publish(now);
        if now.device != self.input.previous.device {
            let status = if state.connected {
                "connected"
            } else {
                "disconnected"
            };
            let _ = writeln!(
                std::io::stderr(),
                "[poe2-gamepad] {status}, family={}",
                state.family
            );
        }
        if ready(PLAYERS_READY) {
            if choice != 0 && self.input.keyboard_only {
                (game.assign)(base + PLAYERS, PLAYER, 0);
                game.set_mode(choice);
            } else if self
                .input
                .wants_pad(now, choice, mode, || (game.auto)((game.settings)()))
            {
                game.select(mode, self.input.last_keyboard, now.device);
            }
            // SAFETY: both managers are ready. UI objects are used only on this tick.
            unsafe { self.settings.sync(base, (game.mode)(), now.device) };
        }
        self.input.previous = now;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn keyboard_lock_and_auto_detection() {
        let mut input = Input::default();
        let pad = Frame::from(pad::PadState {
            connected: true,
            buttons: 1,
            ..Default::default()
        });
        assert!(!input.enabled(0, WASD, false));
        assert!(input.enabled(0, WASD, true));
        assert!(!input.wants_pad(pad, 0, WASD, || false));
        assert!(input.wants_pad(pad, 0, WASD, || true));
        assert!(!input.enabled(MOUSE, CONTROLLER, true));
        assert!(!input.enabled(0, WASD, true));
        assert!(!input.wants_pad(pad, 0, WASD, || true));
        assert!(input.enabled(CONTROLLER, WASD, true));
        assert!(input.wants_pad(pad, CONTROLLER, WASD, || false));
        assert_eq!(input.last_keyboard, WASD);
        assert!(input.wants_pad(pad, 0, CONTROLLER, || false));
        input.previous = pad;
        assert!(!input.wants_pad(pad, 0, CONTROLLER, || true));
    }
}
