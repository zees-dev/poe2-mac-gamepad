//! Main-thread registry. Pad.m retains each adopted GCController until forget/reset.
//! Device IDs follow seats, independent of the current controller and prompt family.
use crate::patch::MAX_PADS;
use std::ffi::c_void;
use std::sync::{Mutex, PoisonError};

/// Mirrors `PadState` in Pad.h. Raw framework values with no extra deadzone:
/// sticks are -1..1 with +y up, triggers 0..1. With no pad, everything is
/// zero including the family.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct PadState {
    pub connected: bool,
    pub family: u32,
    pub lx: f32,
    pub ly: f32,
    pub rx: f32,
    pub ry: f32,
    pub lt: f32,
    pub rt: f32,
    pub buttons: u32,
}

/// A latched control is released once each of its axes is within this band.
const RELEASED_BAND: f32 = 0.2;

/// Identity of a controller Pad.m retains while it is listed here.
type Handle = usize;

#[derive(Clone, Copy)]
struct Held {
    buttons: u32,
    left_stick: bool,
    right_stick: bool,
    left_trigger: bool,
    right_trigger: bool,
}

impl Held {
    const NONE: Held = Held::all(false);
    const ALL: Held = Held::all(true);
    const fn all(on: bool) -> Self {
        Held {
            buttons: if on { u32::MAX } else { 0 },
            left_stick: on,
            right_stick: on,
            left_trigger: on,
            right_trigger: on,
        }
    }
}

#[derive(Clone, Copy)]
struct Seat {
    handle: Handle,
    generation: u64,
    model_key: u64,
    used: bool,
    arm: bool,
    held: Held,
}

impl Seat {
    const EMPTY: Self = Self {
        handle: 0,
        generation: 0,
        model_key: 0,
        used: false,
        arm: false,
        held: Held::NONE,
    };

    fn apply(&mut self, focused: bool, mut s: PadState) -> PadState {
        if !focused {
            self.arm = true;
            return PadState {
                connected: true,
                family: s.family,
                ..PadState::default()
            };
        }
        if self.arm {
            self.arm = false;
            self.held = Held::ALL;
        }
        let h = &mut self.held;
        h.buttons &= s.buttons;
        s.buttons &= !h.buttons;
        h.left_stick &= !released(s.lx, s.ly);
        h.right_stick &= !released(s.rx, s.ry);
        h.left_trigger &= !released(s.lt, 0.0);
        h.right_trigger &= !released(s.rt, 0.0);
        if h.left_stick {
            (s.lx, s.ly) = (0.0, 0.0);
        }
        if h.right_stick {
            (s.rx, s.ry) = (0.0, 0.0);
        }
        if h.left_trigger {
            s.lt = 0.0;
        }
        if h.right_trigger {
            s.rt = 0.0;
        }
        s
    }
}

fn released(x: f32, y: f32) -> bool {
    x.abs() <= RELEASED_BAND && y.abs() <= RELEASED_BAND
}

#[derive(Default, Clone, Copy)]
pub struct PadEntry {
    pub id: u32,
    pub generation: u64,
    pub state: PadState,
}

#[derive(Default)]
pub struct PollResult {
    pub pads: [PadEntry; MAX_PADS],
    pub primary: u32,
}

struct Pads {
    seats: [Seat; MAX_PADS],
    order: Vec<usize>,
}

impl Pads {
    const fn new() -> Self {
        Self {
            seats: [Seat::EMPTY; MAX_PADS],
            order: Vec::new(),
        }
    }

    fn position(&self, pad: Handle) -> Option<usize> {
        self.order.iter().position(|&i| self.seats[i].handle == pad)
    }

    fn adopt(&mut self, pad: Handle, model_key: u64) -> bool {
        if pad == 0 || self.position(pad).is_some() {
            return false;
        }
        let Some((i, seat)) = self
            .seats
            .iter_mut()
            .enumerate()
            .filter(|(_, s)| s.handle == 0)
            .min_by_key(|(_, s)| {
                if s.used && model_key != 0 && s.model_key == model_key {
                    0
                } else if !s.used {
                    1
                } else {
                    2
                }
            })
        else {
            return false;
        };
        *seat = Seat {
            handle: pad,
            model_key,
            used: true,
            arm: true,
            held: Held::NONE,
            generation: seat.generation.wrapping_add(1).max(1),
        };
        self.order.push(i);
        true
    }

    fn promote(&mut self, pad: Handle) {
        if let Some(pos) = self.position(pad).filter(|&pos| pos != 0) {
            self.order[..=pos].rotate_right(1);
        }
    }

    fn forget(&mut self, pad: Handle) -> bool {
        let Some(pos) = self.position(pad) else {
            return false;
        };
        let seat = &mut self.seats[self.order.remove(pos)];
        seat.handle = 0;
        seat.generation = seat.generation.wrapping_add(1);
        true
    }

    fn apply(
        &mut self,
        focused: bool,
        manual: Option<u32>,
        raw: [(u64, Option<PadState>); MAX_PADS],
    ) -> PollResult {
        let mut result = PollResult::default();
        for &i in &self.order {
            let seat = &mut self.seats[i];
            let id = i as u32 + 1;
            let (generation, sample) = raw[i];
            let Some(state) = sample.filter(|s| s.connected && generation == seat.generation)
            else {
                seat.arm = true;
                continue;
            };
            seat.arm |= manual == Some(id);
            result.pads[i] = PadEntry {
                id,
                generation,
                state: seat.apply(focused, state),
            };
            if result.primary == 0 {
                result.primary = id;
            }
        }
        result
    }
}

static PADS: Mutex<Pads> = Mutex::new(Pads::new());

fn with<R>(f: impl FnOnce(&mut Pads) -> R) -> R {
    // Nothing panics while locked, so poisoning cannot occur; recover anyway.
    f(&mut PADS.lock().unwrap_or_else(PoisonError::into_inner))
}

#[cfg(not(test))]
fn read(pad: Handle) -> Option<PadState> {
    extern "C" {
        fn PadRead(controller: *const c_void, out: *mut PadState) -> bool;
    }
    let mut s = PadState::default();
    // SAFETY: `pad` is listed, so Pad.m still retains that controller, and
    // `s` is a valid, exclusive PadState for the duration of the call.
    unsafe { PadRead(pad as *const c_void, &mut s) }.then_some(s)
}

#[cfg(test)]
fn read(_pad: Handle) -> Option<PadState> {
    None
}

pub fn handle_of(id: u32) -> *const c_void {
    with(|p| {
        p.seats
            .get(id.wrapping_sub(1) as usize)
            .map_or(std::ptr::null(), |s| s.handle as *const c_void)
    })
}

pub fn manual_target(p1: Option<u32>, p2: Option<u32>) -> Option<u32> {
    with(|p| {
        // Match the session's priority, including lowest ID when P2 is current.
        let primary = p.order.first().map(|&i| i as u32 + 1);
        p1.into_iter()
            .chain(primary)
            .chain(1..=MAX_PADS as u32)
            .find(|&id| {
                Some(id) != p2
                    && p.seats
                        .get(id.wrapping_sub(1) as usize)
                        .is_some_and(|s| s.handle != 0)
            })
    })
}

pub fn poll_all(focused: bool, manual_entry_id: Option<u32>) -> PollResult {
    // Never call the adapter with the registry locked. A reentrant replacement
    // must not inherit the old controller's sample.
    let handles = with(|p| p.seats.map(|s| (s.generation, s.handle)));
    let raw = handles
        .map(|(generation, handle)| (generation, if handle == 0 { None } else { read(handle) }));
    with(|p| p.apply(focused, manual_entry_id, raw))
}

#[export_name = "PadPoll"]
pub extern "C" fn pad_poll(focused: bool) -> PadState {
    let result = poll_all(focused, None);
    result
        .pads
        .get(result.primary.wrapping_sub(1) as usize)
        .map_or_else(PadState::default, |p| p.state)
}

/// Pad.m: a controller with an extended profile connected. True when newly
/// listed; Pad.m then retains it until `PadForget` or `PadReset`.
#[export_name = "PadAdopt"]
pub extern "C" fn pad_adopt(controller: *const c_void) -> bool {
    if controller.is_null() {
        return false;
    }
    #[cfg(not(test))]
    let model = {
        extern "C" {
            fn PadModelKey(controller: *const c_void) -> u64;
        }
        // SAFETY: the adapter passes a live extended controller.
        unsafe { PadModelKey(controller) }
    };
    #[cfg(test)]
    let model = 0;
    with(|p| p.adopt(controller as Handle, model))
}

/// Pad.m: macOS marked a controller current.
#[export_name = "PadPromote"]
pub extern "C" fn pad_promote(controller: *const c_void) {
    with(|p| p.promote(controller as Handle))
}

/// Pad.m: a controller disconnected. True when it was listed and is now
/// dropped, so Pad.m may release it.
#[export_name = "PadForget"]
pub extern "C" fn pad_forget(controller: *const c_void) -> bool {
    with(|p| p.forget(controller as Handle))
}

/// Pad.m: forget every pad and latch before releasing them.
#[export_name = "PadReset"]
pub extern "C" fn pad_reset() {
    with(|p| {
        p.order.clear();
        for seat in &mut p.seats {
            // A stop/start between ticks must still look like a replacement.
            *seat = Seat {
                generation: seat.generation,
                ..Seat::EMPTY
            };
        }
    })
}

const _: () = {
    assert!(size_of::<PadState>() == 36);
    assert!(std::mem::offset_of!(PadState, family) == 4);
    assert!(std::mem::offset_of!(PadState, buttons) == 32);
};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn affinity_and_capacity() {
        let mut pads = Pads::new();
        assert!(!pads.adopt(0, 10));
        assert!(pads.adopt(1, 10) && pads.adopt(2, 10));
        assert!(!pads.adopt(1, 20));
        assert!(pads.forget(1) && !pads.forget(1));
        assert!(pads.adopt(3, 20));
        assert_eq!(pads.order, [1, 2]);
        assert!(pads.adopt(4, 10));
        assert_eq!(pads.order, [1, 2, 0]);
        assert_eq!(pads.seats[0].generation, 3);
        for i in 3..MAX_PADS {
            assert!(pads.adopt(i + 2, 10));
        }
        assert!(!pads.adopt(100, 10));
        assert!(pads.forget(2) && pads.adopt(100, 30));
        assert_eq!(pads.seats[1].handle, 100);
    }

    #[test]
    fn guard_and_handoff() {
        let mut pads = Pads::new();
        assert!(pads.adopt(1, 1));
        let held = PadState {
            connected: true,
            family: 1,
            buttons: 3,
            lx: -1.,
            rx: 1.,
            lt: 0.8,
            rt: 0.7,
            ..PadState::default()
        };
        let neutral = PadState {
            connected: true,
            family: 1,
            ..PadState::default()
        };

        let other = PadState {
            family: 3,
            buttons: 4,
            ..neutral
        };
        let poll = |pads: &mut Pads, focused, a, b, manual| {
            let mut samples = [(0, None); MAX_PADS];
            samples[0] = (1, Some(a));
            samples[1] = (1, Some(b));
            pads.apply(focused, manual, samples)
        };
        assert_eq!(
            poll(&mut pads, true, held, other, None).pads[0].state,
            neutral
        );
        let released = PadState {
            buttons: 2,
            lx: 0.2,
            rt: 0.,
            ..held
        };
        poll(&mut pads, true, released, other, None);
        assert!(pads.adopt(2, 3));
        let result = poll(&mut pads, true, held, other, None);
        let guarded = result.pads[0].state;
        assert_eq!(
            (
                guarded.buttons,
                guarded.lx,
                guarded.rx,
                guarded.lt,
                guarded.rt
            ),
            (1, -1., 0., 0., 0.7)
        );
        assert_eq!(result.pads[1].state.buttons, 0);
        assert_eq!(result.pads[1].state.family, 3);
        poll(&mut pads, true, neutral, neutral, None);
        let result = poll(&mut pads, true, held, other, Some(2));
        assert_eq!(result.pads[0].state, held);
        assert_eq!(result.pads[1].state.buttons, 0);
        poll(&mut pads, false, held, other, None);
        pads.promote(2);
        let result = poll(&mut pads, true, held, other, None);
        assert_eq!(result.primary, 2);
        assert_eq!(result.pads[0].state, neutral);
        assert_eq!(result.pads[1].state.buttons, 0);
        // Promoting a seat never clears buttons still held since focus loss.
        pads.promote(1);
        let result = poll(&mut pads, true, held, other, None);
        assert_eq!(result.pads[0].state, neutral);
        assert_eq!(result.pads[1].state.buttons, 0);
        poll(&mut pads, true, neutral, neutral, None);
        // Disconnecting one controller must not suppress the surviving player's held inputs.
        assert_eq!(
            poll(&mut pads, true, held, other, None).pads[1].state,
            other
        );
        assert!(pads.forget(1));
        let result = poll(&mut pads, true, held, other, None);
        assert_eq!(result.primary, 2);
        assert_eq!(result.pads[1].state, other);
    }
}
