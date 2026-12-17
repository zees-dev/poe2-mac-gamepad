//! One-player gamepad state over the Objective-C adapter in Pad.m.
//!
//! Pad.m retains controllers, observes GameController notifications and reads
//! raw values. This module owns everything else: which pad is active, backup
//! promotion and the stuck-input guard. Call it on the main thread only;
//! GameController posts its notifications there.
//!
//! Follow the extended gamepad macOS marks current. On disconnect, promote the
//! first remaining pad. Whenever input resumes after a gap (first pad adopted,
//! active pad lost, focus regained) each control already held reads neutral
//! until it is first seen released.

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

struct Pads {
    list: Vec<Handle>, // connection order; [0] is active
    arm: bool,         // the next focused poll latches every held control
    held: Held,
}

impl Pads {
    const fn new() -> Self {
        Pads {
            list: Vec::new(),
            arm: false,
            held: Held::NONE,
        }
    }

    fn adopt(&mut self, pad: Handle) -> bool {
        if pad == 0 || self.list.contains(&pad) {
            return false;
        }
        self.arm |= self.list.is_empty();
        self.list.push(pad);
        true
    }

    fn promote(&mut self, pad: Handle) {
        let Some(index) = self.list.iter().position(|&p| p == pad) else {
            return;
        };
        if index == 0 {
            return;
        }
        self.list.remove(index);
        self.list.insert(0, pad);
        // Held controls belong to the previous pad. Keep any pending guard.
        self.held = Held::NONE;
    }

    fn forget(&mut self, pad: Handle) -> bool {
        let Some(index) = self.list.iter().position(|&p| p == pad) else {
            return false;
        };
        self.arm |= index == 0;
        self.list.remove(index);
        true
    }

    /// Guard one raw sample of the active pad; `None` when there is none.
    fn apply(&mut self, focused: bool, raw: Option<PadState>) -> PadState {
        let Some(mut s) = raw else {
            return PadState::default();
        };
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

pub(crate) fn active() -> *const c_void {
    with(|p| p.list.first().copied().unwrap_or_default() as *const c_void)
}

/// Manual re-entry latches held controls. Automatic entry keeps the activating press.
pub fn poll(focused: bool, manual_entry: bool) -> PadState {
    // Read outside the lock so the adapter can never re-enter it.
    let raw = with(|p| p.list.first().copied()).and_then(read);
    with(|p| {
        p.arm |= manual_entry;
        p.apply(focused, raw)
    })
}

#[export_name = "PadPoll"]
pub extern "C" fn pad_poll(focused: bool) -> PadState {
    poll(focused, false)
}

/// Pad.m: a controller with an extended profile connected. True when newly
/// listed; Pad.m then retains it until `PadForget` or `PadReset`.
#[export_name = "PadAdopt"]
pub extern "C" fn pad_adopt(controller: *const c_void) -> bool {
    with(|p| p.adopt(controller as Handle))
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
    with(|p| *p = Pads::new())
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
    fn guard_and_handoff() {
        let mut pads = Pads::new();
        assert!(pads.adopt(1) && !pads.adopt(1) && pads.adopt(2));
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
        assert_eq!(pads.apply(true, Some(held)), neutral);
        let released = PadState {
            buttons: 2,
            lx: 0.2,
            rt: 0.,
            ..held
        };
        pads.apply(true, Some(released));
        let guarded = pads.apply(true, Some(held));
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
        pads.promote(2);
        assert_eq!(pads.apply(true, Some(held)), held);
        assert_eq!(pads.apply(false, Some(held)), neutral);
        pads.promote(1);
        assert_eq!(pads.apply(true, Some(held)), neutral);
        pads.apply(true, Some(neutral));
        assert_eq!(pads.apply(true, Some(held)), held);
        assert!(pads.forget(1));
        assert_eq!(pads.list, [2]);
        assert_eq!(pads.apply(true, Some(held)), neutral);
    }
}
