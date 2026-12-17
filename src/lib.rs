//! Controller core for the native Mac client. The release library is linked into the
//! native dylib with panic=abort. No unwinding through the C ABI is allowed.
#![deny(unsafe_op_in_unsafe_fn)]

mod game;
mod haptics;
mod pad;
pub mod patch;
mod provider;
mod settings;
mod wave;

use std::cell::RefCell;
use std::sync::atomic::{AtomicI32, Ordering};

// Picker callbacks can run synchronously during a refresh. Consume the latest
// request on the next frame without borrowing the main-thread session twice.
static CHOICE: AtomicI32 = AtomicI32::new(0);
fn choose_input(mode: i32) {
    CHOICE.store(mode, Ordering::Release);
}

thread_local! {
    static SESSION: RefCell<game::Session> = RefCell::default();
}

/// Called only by the verified Objective-C update hook on the main thread.
/// The executable stays mapped for the lifetime of the game.
#[no_mangle]
unsafe extern "C" fn pg_frame(base: usize, focused: bool, key_pressed: bool) {
    let _ = SESSION.try_with(|session| {
        if let Ok(mut session) = session.try_borrow_mut() {
            // SAFETY: the native entry has checked the image and update method.
            unsafe { session.tick(base, focused, key_pressed) }
        }
    });
}
