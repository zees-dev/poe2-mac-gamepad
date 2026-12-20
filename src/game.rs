//! Only the main-thread update and the picker listener change session state.
use crate::layout::Layout;
use crate::{
    haptics, pad,
    patch::*,
    provider::{self, SlotFrame},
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

    fn assigned(&self, player: usize) -> Option<u32> {
        let slot = (self.assigned)(self.players, player);
        (slot & PRESENT != 0).then_some(slot as u32)
    }

    fn select_p1(&self, mut mode: i32, fallback: i32, device: u32, coop: bool) {
        if !matches!(mode, MOUSE | WASD | CONTROLLER) {
            return;
        }
        let old = self.assigned(PLAYER_1);
        if old != Some(device) {
            // Solo changes need fresh prompts. Leaving Controller in co-op
            // would also tear down the other player's input.
            if !coop && mode == CONTROLLER && old.is_some() && fallback != 0 {
                if !(self.assign)(self.players, PLAYER_1, 0) {
                    return;
                }
                self.set_mode(fallback);
                mode = (self.mode)();
            }
            if !(self.assign)(self.players, PLAYER_1, PRESENT | u64::from(device)) {
                return;
            }
        }
        if mode != CONTROLLER {
            self.set_mode(CONTROLLER);
        }
    }
}

type Frames = [SlotFrame; MAX_PADS];

fn live(frames: &Frames, id: Option<u32>) -> Option<u32> {
    id.filter(|&id| id != 0 && frames.get(id as usize - 1).is_some_and(|f| f.id == id))
}

#[derive(Debug, PartialEq)]
enum Transition {
    Keep,
    Select(u32),
    Keyboard(i32),
    ReturnToKeyboard,
}

struct Input<'a> {
    now: &'a Frames,
    primary: u32,
    activated: [bool; MAX_PADS],
    p1: Option<u32>,
    p2: Option<u32>,
    coop: bool,
}

impl Input<'_> {
    fn transition(
        &self,
        choice: i32,
        mode: i32,
        key: bool,
        auto: impl FnOnce() -> bool,
    ) -> Transition {
        use Transition::*;
        let available = |id| id != 0 && self.p2 != Some(id);
        let preferred = || {
            live(self.now, Some(self.primary))
                .filter(|&id| available(id))
                .or_else(|| self.now.iter().map(|f| f.id).find(|&id| available(id)))
        };
        let first_press = || {
            self.now
                .iter()
                .zip(self.activated)
                .find(|(f, pressed)| *pressed && available(f.id))
                .map(|(f, _)| f.id)
        };
        let current = live(self.now, self.p1).filter(|&id| available(id));
        match choice {
            MOUSE | WASD if !self.coop => Keyboard(choice),
            CONTROLLER => current.or_else(preferred).map_or(Keep, Select),
            0 if mode != CONTROLLER => first_press().filter(|_| auto()).map_or(Keep, Select),
            0 if key && !self.coop => ReturnToKeyboard,
            0 if current.is_none() => first_press()
                .or_else(|| if self.coop { None } else { preferred() })
                .map_or(Keep, Select),
            _ => Keep,
        }
    }
}

fn device_changes(
    announced: &mut [u64; MAX_PADS],
    current: &[u64; MAX_PADS],
    mut emit: impl FnMut(usize, usize),
    mut before_connects: impl FnMut(),
) {
    for i in 0..MAX_PADS {
        if announced[i] != 0 && announced[i] != current[i] {
            emit(MANAGER_DISCONNECT_SIGNAL, i);
            announced[i] = 0;
        }
    }
    before_connects();
    for i in 0..MAX_PADS {
        if current[i] != 0 && announced[i] != current[i] {
            emit(MANAGER_CONNECT_SIGNAL, i);
            announced[i] = current[i];
        }
    }
}

#[derive(Default)]
pub(crate) struct Session {
    installed: Option<Game>,
    stopped: bool,
    last_keyboard: i32,
    previous: Frames,
    previous_gen: [u64; MAX_PADS],
    announced: [u64; MAX_PADS],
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

        let manual_target =
            if choice == CONTROLLER && mode != CONTROLLER && ready(image.players_ready) {
                pad::manual_target(game.assigned(PLAYER_1), game.assigned(PLAYER_2))
            } else {
                None
            };
        let polled = pad::poll_all(focused, manual_target);
        let now = polled.pads.map(|p| SlotFrame::new(p.id, p.state));
        let generations = polled.pads.map(|p| p.generation);
        // When a seat is replaced in one tick, publish it cleared while
        // disconnect listeners run, then publish the replacement before connect.
        let replaced = (0..MAX_PADS).any(|i| {
            self.announced[i] != 0 && self.announced[i] != generations[i] && generations[i] != 0
        });
        if replaced {
            let mut retiring = now;
            for (i, slot) in retiring.iter_mut().enumerate() {
                if self.announced[i] != 0 && self.announced[i] != generations[i] {
                    *slot = SlotFrame::default();
                }
            }
            provider::publish(&retiring);
        } else {
            provider::publish(&now);
        }
        // Native callbacks can query the provider and change player assignments.
        // Retire stale generations before announcing any replacement.
        device_changes(
            &mut self.announced,
            &generations,
            |offset, i| {
                let id = i as u32 + 1;
                // SAFETY: the verified manager is ready and publishing has finished.
                unsafe { provider::emit_device_signal(image.manager, offset, id) };
                let (status, family) = if offset == MANAGER_CONNECT_SIGNAL {
                    ("connected", now[i].family)
                } else {
                    ("disconnected", self.previous[i].family)
                };
                let _ = writeln!(
                    stderr(),
                    "[poe2-gamepad] {status}, id={id}, family={family}"
                );
            },
            || {
                if replaced {
                    provider::publish(&now);
                }
            },
        );
        provider::drain_lights();
        if ready(image.players_ready) {
            let mode = (game.mode)();
            let p1 = game.assigned(PLAYER_1);
            let p2 = game.assigned(PLAYER_2);
            // SAFETY: the image is verified and the frame owns its world state.
            let coop = p2.is_some() || unsafe { settings::coop_in_world(image) };
            let input = Input {
                now: &now,
                primary: polled.primary,
                p1,
                p2,
                coop,
                activated: std::array::from_fn(|i| {
                    let prev = if generations[i] == self.previous_gen[i] {
                        self.previous[i]
                    } else {
                        SlotFrame::default()
                    };
                    now[i].activated(prev)
                }),
            };
            match input.transition(choice, mode, focused && key_pressed, || {
                (game.auto)((game.settings)())
            }) {
                Transition::Keep => {
                    if coop && matches!(choice, MOUSE | WASD) {
                        self.settings.invalidate();
                    }
                }
                Transition::Keyboard(choice) => {
                    (game.assign)(image.players, PLAYER_1, 0);
                    game.set_mode(choice);
                }
                Transition::Select(id) => game.select_p1(mode, self.last_keyboard, id, coop),
                // SAFETY: verified image, main thread, both managers ready.
                Transition::ReturnToKeyboard => unsafe { settings::return_to_keyboard(image) },
            }
            let mode = (game.mode)();
            let p1 = game.assigned(PLAYER_1);
            let p2 = game.assigned(PLAYER_2);
            // SAFETY: both managers are ready. UI objects are used only on this tick.
            unsafe {
                self.settings.sync(image, mode, &now, p1, p2);
                let players = [p1, p2].map(|id| live(&now, id).unwrap_or(0));
                self.haptics
                    .sync(image, focused && mode == CONTROLLER, players);
            }
        }
        self.previous = now;
        self.previous_gen = generations;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Transition::*;

    #[test]
    fn replacement_retires_the_old_generation_before_connecting() {
        let mut announced = [0; MAX_PADS];
        let mut generations = [0; MAX_PADS];
        let mut changes = Vec::new();
        let mut tick = |current: &[u64; MAX_PADS]| {
            device_changes(
                &mut announced,
                current,
                |offset, i| changes.push((offset, i)),
                || {},
            );
        };
        generations[..2].fill(1);
        tick(&generations);
        tick(&generations);
        generations[..3].copy_from_slice(&[3, 0, 1]);
        tick(&generations);
        tick(&generations);
        assert_eq!(
            changes,
            [
                (MANAGER_CONNECT_SIGNAL, 0),
                (MANAGER_CONNECT_SIGNAL, 1),
                (MANAGER_DISCONNECT_SIGNAL, 0),
                (MANAGER_DISCONNECT_SIGNAL, 1),
                (MANAGER_CONNECT_SIGNAL, 0),
                (MANAGER_CONNECT_SIGNAL, 2),
            ]
        );
        assert_eq!(announced, generations);
    }

    fn pads() -> Frames {
        std::array::from_fn(|i| {
            SlotFrame::new(
                i as u32 + 1,
                pad::PadState {
                    connected: true,
                    ..Default::default()
                },
            )
        })
    }

    #[test]
    fn fresh_pad_input_follows_auto_detection() {
        let now = pads();
        let mut input = Input {
            now: &now,
            primary: 1,
            p1: None,
            p2: None,
            coop: false,
            activated: [false; MAX_PADS],
        };
        assert_eq!(input.transition(0, WASD, false, || true), Keep);
        for i in 0..MAX_PADS {
            input.activated[i] = true;
            assert_eq!(
                input.transition(0, WASD, false, || true),
                Select(i as u32 + 1)
            );
            assert_eq!(input.transition(0, MOUSE, false, || false), Keep);
            input.activated[i] = false;
        }
        assert_eq!(
            input.transition(CONTROLLER, MOUSE, false, || false),
            Select(1)
        );
    }

    #[test]
    fn preserve_p1_and_reserve_p2_even_during_handoff() {
        let mut now = pads();
        now[2] = SlotFrame::default();
        let mut input = Input {
            now: &now,
            primary: 2,
            p1: Some(1),
            p2: None,
            coop: false,
            activated: [false; MAX_PADS],
        };
        let decide =
            |input: &Input, choice, key| input.transition(choice, CONTROLLER, key, || false);
        input.activated[1] = true;
        assert_eq!(decide(&input, 0, false), Keep);
        assert_eq!(decide(&input, CONTROLLER, false), Select(1));
        assert_eq!(decide(&input, 0, true), ReturnToKeyboard);
        assert_eq!(decide(&input, WASD, false), Keyboard(WASD));
        input.p1 = Some(3);
        input.activated[1] = false;
        assert_eq!(decide(&input, 0, false), Select(2));
        input.activated[3] = true;
        assert_eq!(decide(&input, 0, false), Select(4));
        input.coop = true;
        assert_eq!(decide(&input, MOUSE, false), Keep);
        input.p2 = Some(2);
        input.activated[3] = false;
        input.activated[1] = true;
        assert_eq!(decide(&input, 0, true), Keep);
        assert_eq!(decide(&input, CONTROLLER, false), Select(1));
        input.activated[3] = true;
        assert_eq!(decide(&input, 0, false), Select(4));
        input.p1 = Some(1);
        assert_eq!(decide(&input, 0, false), Keep);
    }
}
