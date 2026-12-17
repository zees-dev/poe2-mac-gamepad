//! Controller core for the native Mac client. The release library is linked into the
//! native dylib with panic=abort. No unwinding through the C ABI is allowed.
#![deny(unsafe_op_in_unsafe_fn)]

mod game;
mod haptics;
mod image;
mod layout;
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
unsafe extern "C" fn pg_frame(focused: bool, key_pressed: bool) {
    let Some(image) = layout::LAYOUT.get() else {
        return;
    };
    let _ = SESSION.try_with(|session| {
        if let Ok(mut session) = session.try_borrow_mut() {
            // SAFETY: the native entry has checked the image and update method.
            unsafe { session.tick(image, focused, key_pressed) }
        }
    });
}

// SAFETY: the native bridge passes the main image mapped by dyld. Its
// immutable sections and link edit data remain mapped for the process.
#[no_mangle]
unsafe extern "C" fn pg_bind(base: *const u8, header_len: usize, tick: usize) -> bool {
    let header = unsafe { std::slice::from_raw_parts(base, header_len) };
    let Some(image) = image::Image::parse(header, base as usize, |addr, _, size| {
        if size > isize::MAX as usize {
            return None;
        }
        Some(unsafe { std::slice::from_raw_parts(addr as *const u8, size) })
    }) else {
        return false;
    };
    if image
        .branch(tick)
        .and_then(|p| image.check(p, layout::FRAME_TARGET))
        .is_none()
    {
        return false;
    }
    layout::Layout::resolve(&image).is_some_and(|layout| layout::LAYOUT.set(layout).is_ok())
}
