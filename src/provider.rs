//! The game's input jobs can call these methods concurrently with the frame
//! thread. Publish the device, glyph family and controls together, by value.
use crate::{pad::PadState, patch::*};
use std::sync::{
    atomic::{AtomicUsize, Ordering},
    Mutex, OnceLock,
};

#[derive(Clone, Copy, Default)]
pub(crate) struct Frame {
    pub device: u32,
    art: u32,
    sample: Sample,
}

impl From<PadState> for Frame {
    fn from(p: PadState) -> Self {
        if !p.connected {
            return Self::default();
        }
        let i = p.family as usize;
        let buttons = BUTTONS.iter().enumerate().fold(0, |bits, (i, mask)| {
            bits | (u32::from(p.buttons & mask != 0) << i)
        });
        Self {
            device: DEVICES.get(i).copied().unwrap_or(DEVICES[0]),
            art: PROMPTS.get(i).copied().unwrap_or(PROMPTS[0]),
            sample: Sample {
                buttons,
                lx: p.lx,
                ly: p.ly,
                rx: p.rx,
                ry: p.ry,
                lt: p.lt,
                rt: p.rt,
                valid: 1,
            },
        }
    }
}

impl Frame {
    pub fn activated(self, previous: Frame) -> bool {
        let (s, old) = (self.sample, previous.sample);
        let tilted = |x: f32, y: f32| x * x + y * y > ACTIVATION * ACTIVATION;
        s.valid != 0
            && (s.buttons & !old.buttons != 0
                || (tilted(s.lx, s.ly) && !tilted(old.lx, old.ly))
                || (tilted(s.rx, s.ry) && !tilted(old.rx, old.ry)))
    }
}

type Methods = [usize; PROVIDER_STUBS.len()];
type Allocate = unsafe extern "C" fn(usize) -> *mut u32;
struct Provider {
    methods: Methods,
    allocate: Allocate,
    frame: Mutex<Frame>,
}

// The game keeps a pointer to this table until process exit. None of the
// callback arguments or client-owned allocations are retained by Rust.
static PROVIDER: OnceLock<Provider> = OnceLock::new();

pub(crate) fn publish(frame: Frame) {
    if let Some(p) = PROVIDER.get() {
        *p.frame.lock().unwrap_or_else(|e| e.into_inner()) = frame;
    }
}

// SAFETY: only call on the verified main image once its manager is ready.
// The first word of the live device is an aligned method-table pointer.
pub(crate) unsafe fn install(base: usize) -> bool {
    // SAFETY: only the known arm64 client has these slots and allocator ABI.
    unsafe {
        let expected = &*((base + EMPTY_METHODS) as *const Methods);
        let device = ((base + MANAGER + DEVICE_OFFSET) as *const *mut usize).read();
        let allocate = std::mem::transmute::<usize, Allocate>(base + ALLOCATE);
        attach(base, expected, device, allocate)
    }
}

// SAFETY: device is null or points to a live, aligned table pointer, and
// allocate remains valid for as long as the client can call the provider.
unsafe fn attach(base: usize, expected: &Methods, device: *mut usize, allocate: Allocate) -> bool {
    if device.is_null()
        || !expected
            .iter()
            .zip(PROVIDER_STUBS)
            .all(|(&ptr, offset)| ptr == base + offset)
    {
        return false;
    }
    let old = expected.as_ptr() as usize;
    // SAFETY: the caller guarantees an aligned slot owned by the live game.
    let slot = unsafe { AtomicUsize::from_ptr(device) };
    if slot.load(Ordering::Acquire) != old {
        return false;
    }
    let p = PROVIDER.get_or_init(|| {
        let mut methods = *expected;
        methods[LIST_SLOT] = list as *const () as usize;
        methods[CONNECTED_SLOT] = connected as *const () as usize;
        methods[ART_SLOT] = art as *const () as usize;
        methods[SAMPLE_SLOT] = sample as *const () as usize;
        Provider {
            methods,
            allocate,
            frame: Mutex::default(),
        }
    });
    slot.compare_exchange(
        old,
        p.methods.as_ptr() as usize,
        Ordering::Release,
        Ordering::Relaxed,
    )
    .is_ok()
}

// The ABI passes the device ID by pointer, borrowed only for this call.
fn lookup(id: *const u32) -> Frame {
    if let Some(p) = PROVIDER.get() {
        let frame = *p.frame.lock().unwrap_or_else(|e| e.into_inner());
        // SAFETY: the native callback supplies a readable four-byte ID or null.
        if !id.is_null() && frame.device == unsafe { id.read_unaligned() } {
            return frame;
        }
    }
    Frame::default()
}

extern "C" fn sample(_: usize, id: *const u32) -> Sample {
    lookup(id).sample
}

extern "C" fn connected(_: usize, id: *const u32) -> bool {
    lookup(id).device != 0
}

extern "C" fn art(_: usize, id: *const u32) -> u64 {
    match lookup(id).art {
        0 => 0,
        prompt => PRESENT | u64::from(prompt),
    }
}

extern "C" fn list(_: usize) -> DeviceList {
    let Some(p) = PROVIDER.get() else {
        return DeviceList::default();
    };
    let device = p.frame.lock().unwrap_or_else(|e| e.into_inner()).device;
    if device == 0 {
        return DeviceList::default();
    }
    // SAFETY: enumeration transfers a one-element vector to the game, which
    // frees it with its own allocator. Never hold our mutex across this call.
    unsafe {
        let begin = (p.allocate)(size_of::<u32>());
        if begin.is_null() {
            return DeviceList::default();
        }
        begin.write(device);
        let end = begin.add(1);
        DeviceList {
            begin,
            end,
            cap: end,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stick_activation() {
        let mut pad = PadState {
            connected: true,
            lx: -0.9,
            ry: 0.1,
            ..PadState::default()
        };
        let old = Frame::from(pad);
        assert!(!old.activated(Frame::default()));
        pad.ry = 0.91;
        assert!(Frame::from(pad).activated(old));
    }

    #[test]
    fn one_active_device() {
        unsafe extern "C" fn allocate(_: usize) -> *mut u32 {
            Box::into_raw(Box::new(0))
        }
        let methods = PROVIDER_STUBS;
        let mut foreign = methods;
        foreign[ART_SLOT] += 1;
        let mut slot = foreign.as_ptr() as usize;
        // SAFETY: the simulated device is a stack slot, the allocator is static.
        unsafe {
            assert!(!attach(0, &methods, std::ptr::null_mut(), allocate));
            assert!(!attach(0, &foreign, &mut slot, allocate));
            assert!(!attach(0, &methods, &mut slot, allocate));
            assert_eq!(slot, foreign.as_ptr() as usize);
            slot = methods.as_ptr() as usize;
            assert!(attach(0, &methods, &mut slot, allocate));
            assert_ne!(slot, methods.as_ptr() as usize);
        }
        // SAFETY: attach installed a process-lifetime table on the test device.
        let installed = unsafe { &*(slot as *const Methods) };
        assert_eq!(
            installed[9..13],
            [
                list as *const () as usize,
                connected as *const () as usize,
                art as *const () as usize,
                sample as *const () as usize,
            ]
        );
        // SAFETY: the checked slot above is the sample callback.
        let read: extern "C" fn(usize, *const u32) -> Sample =
            unsafe { std::mem::transmute(installed[12]) };
        assert!(list(0).begin.is_null());
        let mut previous = 0;
        for (family, prompt) in [(0, 1), (1, 2), (2, 5), (3, 1)] {
            let pad = PadState {
                connected: true,
                family,
                lx: -0.5,
                ly: 0.4,
                rx: 0.1,
                ry: -0.2,
                lt: 0.3,
                rt: 0.9,
                ..PadState::default()
            };
            let f = Frame::from(pad);
            publish(f);
            let ids = list(0);
            assert!(!ids.begin.is_null());
            assert_eq!(ids.begin.wrapping_add(1), ids.end);
            assert_eq!(ids.end, ids.cap);
            // SAFETY: only this test uses the matching Box allocator above.
            let id = unsafe { *Box::from_raw(ids.begin) };
            assert!(connected(0, &id) && !connected(0, &previous));
            assert_eq!(art(0, &id), PRESENT | prompt);
            let s = read(0, &id);
            assert_eq!(
                [s.lx, s.ly, s.rx, s.ry, s.lt, s.rt],
                [-0.5, 0.4, 0.1, -0.2, 0.3, 0.9]
            );
            // Apple order, including View and the PlayStation touchpad alias.
            for (i, bit) in [10, 11, 12, 13, 0, 1, 2, 3, 8, 9, 6, 7, 4, 5, 5, 14, 15]
                .into_iter()
                .enumerate()
            {
                let press = Frame::from(PadState {
                    buttons: 1 << i,
                    ..pad
                });
                assert!(press.activated(f) && !press.activated(press));
                publish(press);
                assert_eq!(read(0, &id).buttons, 1 << bit);
                assert_eq!(read(0, &previous), Sample::default());
                // L2 modifies the bar without replacing the other button.
                publish(Frame::from(PadState {
                    buttons: (1 << 15) | (1 << i),
                    lt: 1.0,
                    ..pad
                }));
                let chord = read(0, &id);
                assert_eq!((chord.lt, chord.buttons), (1.0, (1 << 14) | (1 << bit)));
                publish(f);
                assert_eq!(read(0, &id).buttons, 0);
            }
            previous = id;
        }
        publish(Frame::default());
        assert!(!connected(0, &previous) && list(0).begin.is_null());
    }
}
