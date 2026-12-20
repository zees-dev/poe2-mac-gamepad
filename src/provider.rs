//! The game's input jobs can call these methods concurrently with the frame
//! thread. Publish the device, glyph family and controls together, by value.
use crate::layout::Layout;
use crate::{pad::PadState, patch::*};
use std::sync::{
    atomic::{fence, AtomicU32, AtomicU64, AtomicUsize, Ordering},
    OnceLock,
};

#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub(crate) struct SlotFrame {
    pub id: u32,
    pub family: u32,
    pub art: u32,
    sample: Sample,
}

impl SlotFrame {
    pub fn new(id: u32, p: PadState) -> Self {
        if !p.connected {
            return Self::default();
        }
        let i = p.family as usize;
        let buttons = BUTTONS.iter().enumerate().fold(0, |bits, (i, mask)| {
            bits | (u32::from(p.buttons & mask != 0) << i)
        });
        Self {
            id,
            family: p.family,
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

    pub fn activated(self, previous: Self) -> bool {
        let (s, old) = (self.sample, previous.sample);
        let tilted = |x: f32, y: f32| x * x + y * y > ACTIVATION * ACTIVATION;
        s.valid != 0
            && (s.buttons & !old.buttons != 0
                || (tilted(s.lx, s.ly) && !tilted(old.lx, old.ly))
                || (tilted(s.rx, s.ry) && !tilted(old.rx, old.ry)))
    }
}

#[derive(Default)]
struct AtomicSlot {
    identity: AtomicU64,
    controls: AtomicU64,
    left: AtomicU64,
    right: AtomicU64,
    triggers: AtomicU64,
}

impl AtomicSlot {
    fn store(&self, frame: SlotFrame) {
        let s = frame.sample;
        let pair = |x: f32, y: f32| u64::from(x.to_bits()) | (u64::from(y.to_bits()) << 32);
        self.identity.store(
            u64::from(frame.id) | (u64::from(frame.art) << 32),
            Ordering::Relaxed,
        );
        self.controls.store(
            u64::from(s.buttons) | (u64::from(s.valid) << 32) | (u64::from(frame.family) << 40),
            Ordering::Relaxed,
        );
        self.left.store(pair(s.lx, s.ly), Ordering::Relaxed);
        self.right.store(pair(s.rx, s.ry), Ordering::Relaxed);
        self.triggers.store(pair(s.lt, s.rt), Ordering::Relaxed);
    }

    fn load(&self) -> SlotFrame {
        let identity = self.identity.load(Ordering::Relaxed);
        let controls = self.controls.load(Ordering::Relaxed);
        let pair = |v: &AtomicU64| {
            let bits = v.load(Ordering::Relaxed);
            (
                f32::from_bits(bits as u32),
                f32::from_bits((bits >> 32) as u32),
            )
        };
        let (lx, ly) = pair(&self.left);
        let (rx, ry) = pair(&self.right);
        let (lt, rt) = pair(&self.triggers);
        SlotFrame {
            id: identity as u32,
            art: (identity >> 32) as u32,
            family: (controls >> 40) as u32,
            sample: Sample {
                buttons: controls as u32,
                valid: (controls >> 32) as u8,
                lx,
                ly,
                rx,
                ry,
                lt,
                rt,
            },
        }
    }
}

#[derive(Default)]
struct SnapshotBuffer {
    seq: AtomicU64,
    slots: [AtomicSlot; MAX_PADS],
}

impl SnapshotBuffer {
    // Only the main-thread session publishes. Even rejected reads must use
    // atomic payloads because they may overlap a write.
    fn publish(&self, frames: &[SlotFrame; MAX_PADS]) {
        let seq = self.seq.load(Ordering::Relaxed);
        self.seq.store(seq.wrapping_add(1), Ordering::Relaxed);
        fence(Ordering::Release);
        for (slot, &frame) in self.slots.iter().zip(frames) {
            slot.store(frame);
        }
        self.seq.store(seq.wrapping_add(2), Ordering::Release);
    }

    fn read<T>(&self, load: impl Fn() -> T) -> T {
        loop {
            let seq = self.seq.load(Ordering::Acquire);
            if seq & 1 == 0 {
                let value = load();
                // Seeing any later payload store also orders its odd sequence
                // before this final check via the writer's release fence.
                fence(Ordering::Acquire);
                if self.seq.load(Ordering::Relaxed) == seq {
                    return value;
                }
            }
            std::hint::spin_loop();
        }
    }

    fn read_slot(&self, id: u32) -> Option<SlotFrame> {
        let slot = self.slots.get(id.checked_sub(1)? as usize)?;
        let frame = self.read(|| slot.load());
        (frame.id == id).then_some(frame)
    }

    fn ids(&self) -> [u32; MAX_PADS] {
        self.read(|| {
            self.slots
                .each_ref()
                .map(|s| s.identity.load(Ordering::Relaxed) as u32)
        })
    }
}

type Methods = [usize; PROVIDER_SLOTS];
type Allocate = unsafe extern "C" fn(usize) -> *mut u32;
struct Provider {
    methods: Methods,
    allocate: Allocate,
    frames: SnapshotBuffer,
    lights: [AtomicU32; MAX_PADS],
}

// The game keeps a pointer to this table until process exit. None of the
// callback arguments or client-owned allocations are retained by Rust.
static PROVIDER: OnceLock<Provider> = OnceLock::new();

pub(crate) fn publish(frames: &[SlotFrame; MAX_PADS]) {
    if let Some(p) = PROVIDER.get() {
        p.frames.publish(frames);
    }
}

// SAFETY: only call on the verified main image once its manager is ready.
// The first word of the live device is an aligned method-table pointer.
pub(crate) unsafe fn install(image: &Layout) -> bool {
    // SAFETY: only the known arm64 client has these slots and allocator ABI.
    unsafe {
        let expected = &*((image.empty_methods) as *const Methods);
        let device = ((image.manager + DEVICE_OFFSET) as *const *mut usize).read();
        let allocate = std::mem::transmute::<usize, Allocate>(image.allocate);
        attach(&image.provider_stubs, expected, device, allocate)
    }
}

// SAFETY: device is null or points to a live, aligned table pointer, and
// allocate remains valid for as long as the client can call the provider.
unsafe fn attach(
    stubs: &Methods,
    expected: &Methods,
    device: *mut usize,
    allocate: Allocate,
) -> bool {
    if device.is_null() || expected != stubs {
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
        methods[LIGHT_SLOT] = set_lightbar as *const () as usize;
        Provider {
            methods,
            allocate,
            frames: SnapshotBuffer::default(),
            lights: Default::default(),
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

// The ABI passes a readable, possibly unaligned ID or null.
fn lookup(id: *const u32) -> Option<SlotFrame> {
    if id.is_null() {
        return None;
    }
    PROVIDER
        .get()?
        .frames
        .read_slot(unsafe { id.read_unaligned() })
}

extern "C" fn sample(_: usize, id: *const u32) -> Sample {
    lookup(id).map_or_else(Sample::default, |f| f.sample)
}

extern "C" fn connected(_: usize, id: *const u32) -> bool {
    lookup(id).is_some()
}

extern "C" fn art(_: usize, id: *const u32) -> u64 {
    lookup(id).map_or(0, |f| PRESENT | u64::from(f.art))
}

extern "C" fn list(_: usize) -> DeviceList {
    let Some(p) = PROVIDER.get() else {
        return DeviceList::default();
    };
    let ids = p.frames.ids();
    let live = ids.into_iter().filter(|&id| id != 0);
    let count = live.clone().count();
    if count == 0 {
        return DeviceList::default();
    }
    // SAFETY: the client takes ownership of exactly count initialized IDs.
    unsafe {
        let begin = (p.allocate)(count * size_of::<u32>());
        if begin.is_null() {
            return DeviceList::default();
        }
        for (i, id) in live.enumerate() {
            begin.add(i).write(id);
        }
        let end = begin.add(count);
        DeviceList {
            begin,
            end,
            cap: end,
        }
    }
}

const LIGHT_PENDING: u32 = 1 << 31;

extern "C" fn set_lightbar(_: usize, id: *const u32, color: u64) -> bool {
    let (Some(p), Some(frame)) = (PROVIDER.get(), lookup(id)) else {
        return false;
    };
    p.lights[frame.id as usize - 1].store(
        LIGHT_PENDING | (color as u32 & 0x01ff_ffff),
        Ordering::Release,
    );
    true
}

#[cfg(not(test))]
extern "C" {
    fn PadSetLight(controller: *const std::ffi::c_void, has_color: bool, r: f32, g: f32, b: f32);
}
#[cfg(test)]
use tests::PadSetLight;

pub(crate) fn drain_lights() {
    let Some(p) = PROVIDER.get() else { return };
    for (i, light) in p.lights.iter().enumerate() {
        let cmd = light.swap(0, Ordering::AcqRel);
        if cmd & LIGHT_PENDING == 0 {
            continue;
        }
        let handle = crate::pad::handle_of(i as u32 + 1);
        if !handle.is_null() {
            let channel = |shift: u32| ((cmd >> shift) & 255) as f32 / 255.;
            // SAFETY: only the main thread drains commands for retained controllers.
            unsafe {
                PadSetLight(
                    handle,
                    cmd & (1 << 24) != 0,
                    channel(0),
                    channel(8),
                    channel(16),
                )
            };
        }
    }
}

#[repr(C)]
struct Traversal {
    list: *mut usize,
    next: *mut u8,
    prev: usize,
}

// SAFETY: the verified, initialized manager owns this signal and its packed
// listener records. Only emit on the main thread, outside publication.
pub(crate) unsafe fn emit_device_signal(manager: usize, signal_offset: usize, device_id: u32) {
    unsafe {
        let list = (manager + signal_offset) as *mut usize;
        let first = list.add(1).read() as *mut u8;
        if first.is_null() || first.cast::<usize>().read() == 0 {
            return;
        }
        let mut frame = Traversal {
            list,
            next: first,
            prev: list.read(),
        };
        let cursor = &raw mut frame;
        let address = cursor as usize;
        list.write(address);
        // The native removal path patches active cursors. Advance before
        // notifying and never touch the current record after that callback.
        // If a callback destroys the list it clears `(*cursor).next`, so only
        // unlink when traversal finishes at a terminator record.
        while !(*cursor).next.is_null() {
            let curr = (*cursor).next;
            let methods = curr.cast::<*const usize>().read();
            if methods.is_null() {
                let owner = (*cursor).list;
                if !owner.is_null() && owner.read() == address {
                    owner.write((*cursor).prev);
                }
                return;
            }
            let size: unsafe extern "C" fn(*mut u8) -> usize =
                std::mem::transmute(methods.add(SIGNAL_RECORD_SIZE_SLOT).read());
            let bytes = size(curr);
            if bytes == 0 {
                let owner = (*cursor).list;
                if !owner.is_null() && owner.read() == address {
                    owner.write((*cursor).prev);
                }
                return;
            }
            (*cursor).next = curr.add(bytes);
            let methods = curr.cast::<*const usize>().read();
            let notify: unsafe extern "C" fn(*mut u8, u32) =
                std::mem::transmute(methods.add(SIGNAL_RECORD_NOTIFY_SLOT).read());
            notify(curr, device_id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pad;
    use std::ptr;

    thread_local! {
        static LIGHT: std::cell::Cell<Option<(usize,bool,[f32;3])>> = const { std::cell::Cell::new(None) };
    }

    #[allow(non_snake_case)]
    pub(super) unsafe extern "C" fn PadSetLight(
        controller: *const std::ffi::c_void,
        has_color: bool,
        r: f32,
        g: f32,
        b: f32,
    ) {
        LIGHT.set(Some((controller as usize, has_color, [r, g, b])));
    }

    unsafe extern "C" fn allocate(bytes: usize) -> *mut u32 {
        Box::into_raw(vec![0u32; bytes / size_of::<u32>()].into_boxed_slice()).cast()
    }

    fn devices() -> Box<[u32]> {
        let ids = list(0);
        assert_eq!(ids.end, ids.cap);
        if ids.begin.is_null() {
            assert!(ids.end.is_null());
            return Box::default();
        }
        // SAFETY: the test allocator returned a boxed slice of exactly this length.
        unsafe {
            let len = ids.end.offset_from_unsigned(ids.begin);
            Box::from_raw(ptr::slice_from_raw_parts_mut(ids.begin, len))
        }
    }

    #[test]
    fn activation_and_button_mapping() {
        let mut pad = PadState {
            connected: true,
            lx: -0.9,
            ry: 0.1,
            ..PadState::default()
        };
        let old = SlotFrame::new(1, pad);
        assert!(!old.activated(SlotFrame::default()));
        pad.ry = 0.91;
        assert!(SlotFrame::new(1, pad).activated(old));
        // Apple order including View and the PlayStation touchpad alias.
        for (i, bit) in [10, 11, 12, 13, 0, 1, 2, 3, 8, 9, 6, 7, 4, 5, 5, 14, 15]
            .into_iter()
            .enumerate()
        {
            let press = SlotFrame::new(
                1,
                PadState {
                    buttons: 1 << i,
                    ..pad
                },
            );
            assert!(press.activated(old) && !press.activated(press));
            assert_eq!(press.sample.buttons, 1 << bit);
            let chord = SlotFrame::new(
                1,
                PadState {
                    buttons: (1 << 15) | (1 << i),
                    lt: 1.,
                    ..pad
                },
            );
            assert_eq!(
                (chord.sample.lt, chord.sample.buttons),
                (1., (1 << 14) | (1 << bit))
            );
        }
    }

    #[test]
    fn native_callbacks_and_concurrent_publication() {
        let methods = [1; PROVIDER_SLOTS];
        let mut foreign = methods;
        foreign[ART_SLOT] += 1;
        let mut slot = foreign.as_ptr() as usize;
        // SAFETY: the simulated device is a stack slot, the allocator is static.
        unsafe {
            assert!(!attach(&methods, &methods, std::ptr::null_mut(), allocate));
            assert!(!attach(&methods, &foreign, &mut slot, allocate));
            assert!(!attach(&methods, &methods, &mut slot, allocate));
            assert_eq!(slot, foreign.as_ptr() as usize);
            slot = methods.as_ptr() as usize;
            assert!(attach(&methods, &methods, &mut slot, allocate));
            assert_ne!(slot, methods.as_ptr() as usize);
        }
        // SAFETY: attach installed a process-lifetime table on the test device.
        let installed = unsafe { &*(slot as *const Methods) };
        assert_eq!(
            installed[9..14],
            [
                list as *const () as usize,
                connected as *const () as usize,
                art as *const () as usize,
                sample as *const () as usize,
                set_lightbar as *const () as usize,
            ]
        );

        assert!(devices().is_empty());
        let mut frames = [SlotFrame::default(); MAX_PADS];
        for (id, family) in [(1, 0), (2, 1), (4, 2), (5, 3), (8, 2)] {
            frames[id - 1] = SlotFrame::new(
                id as u32,
                PadState {
                    connected: true,
                    family,
                    lx: -0.5,
                    ly: 0.4,
                    rx: 0.1,
                    ry: -0.2,
                    lt: 0.3,
                    rt: 0.9,
                    buttons: 1 << id,
                },
            );
        }
        publish(&frames);
        assert_eq!(&*devices(), &[1, 2, 4, 5, 8]);
        for (id, prompt) in [(1, 1), (2, 2), (4, 5), (5, 1), (8, 5)] {
            assert!(connected(0, &id));
            assert_eq!(art(0, &id), PRESENT | prompt);
            assert_eq!(sample(0, &id), frames[id as usize - 1].sample);
        }
        for id in [ptr::null(), &0, &3, &9, &u32::MAX] {
            assert!(!connected(0, id));
            assert_eq!(sample(0, id), Sample::default());
            assert_eq!(art(0, id), 0);
            assert!(!set_lightbar(0, id, 0));
        }
        assert!(pad::pad_adopt(11 as *const _));
        assert!(pad::pad_adopt(22 as *const _));
        assert!(set_lightbar(0, &2, 0));
        assert!(set_lightbar(0, &2, 0xffff_ffff_ff80_40ff));
        drain_lights();
        assert_eq!(
            LIGHT.take(),
            Some((22, true, [1., 64. / 255., 128. / 255.]))
        );
        drain_lights();
        assert_eq!(LIGHT.take(), None);
        assert!(set_lightbar(0, &1, 0));
        drain_lights();
        assert_eq!(LIGHT.take(), Some((11, false, [0.; 3])));
        pad::pad_reset();

        // One writer owns the process-wide provider. Every reader must see
        // one complete version per call, even while the live set changes.
        let mut other = [SlotFrame::default(); MAX_PADS];
        for id in [1, 3, 6, 7] {
            other[id - 1] = SlotFrame::new(
                id as u32,
                PadState {
                    connected: true,
                    family: 2,
                    lx: 0.5,
                    ly: -0.4,
                    rx: -0.1,
                    ry: 0.2,
                    lt: 0.7,
                    rt: 0.1,
                    buttons: 1,
                },
            );
        }
        let barrier = std::sync::Barrier::new(5);
        std::thread::scope(|scope| {
            for _ in 0..4 {
                scope.spawn(|| {
                    barrier.wait();
                    for _ in 0..5000 {
                        let s = sample(0, &1);
                        assert!(s == frames[0].sample || s == other[0].sample);
                        assert!(connected(0, &1));
                        assert!([PRESENT | 1, PRESENT | 5].contains(&art(0, &1)));
                        assert!(matches!(&*devices(), [1, 2, 4, 5, 8] | [1, 3, 6, 7]));
                        let f = PROVIDER.get().unwrap().frames.read_slot(1).unwrap();
                        assert!(f == frames[0] || f == other[0]);
                    }
                });
            }
            barrier.wait();
            for i in 0..20000 {
                publish(if i % 2 == 0 { &other } else { &frames });
            }
        });
        publish(&[SlotFrame::default(); MAX_PADS]);
        assert!(!connected(0, &1) && devices().is_empty());
    }

    #[test]
    fn listener_removal_nested_dispatch_and_destruction() {
        #[repr(C)]
        #[derive(Default)]
        struct Manager {
            reserved: usize,
            cursor: usize,
            first: usize,
            calls: Vec<(usize, u32)>,
        }
        unsafe extern "C" fn size(curr: *mut u8) -> usize {
            unsafe { curr.cast::<usize>().add(1).read() * size_of::<usize>() }
        }
        unsafe extern "C" fn notify(curr: *mut u8, id: u32) {
            // Record layout: methods, size in words, manager, listener tag, padding.
            unsafe {
                let words = curr.cast::<usize>();
                let manager = words.add(2).read() as *mut Manager;
                let tag = words.add(3).read();
                (*manager).calls.push((tag, id));
                let cursor = (*manager).cursor as *mut Traversal;
                if tag == 1 {
                    // Remove this five-word record and move the remaining
                    // two records and terminator into its place.
                    ptr::copy((*cursor).next.cast::<usize>(), words, 4 + 6 + 1);
                    (*cursor).next = curr;
                    emit_device_signal(manager as usize, MANAGER_CONNECT_SIGNAL, 7);
                } else if tag == 2 && id == 9 {
                    // Simulate native signal teardown: clear next without relying on list=null.
                    (*manager).first = 0;
                    (*manager).cursor = 0xdead_beef;
                    (*cursor).next = ptr::null_mut();
                }
            }
        }
        let methods = [
            0,
            0,
            size as *const () as usize,
            0,
            notify as *const () as usize,
        ];
        let table = methods.as_ptr() as usize;
        let mut manager = Manager::default();
        let address = &raw mut manager as usize;
        let mut records = [
            table, 5, address, 1, 0, table, 4, address, 2, table, 6, address, 3, 0, 0, 0,
        ];
        // SAFETY: the synthetic manager and its variable-size records live for all callbacks.
        unsafe {
            emit_device_signal(address, MANAGER_CONNECT_SIGNAL, 1);
            manager.first = records.as_mut_ptr() as usize;
            emit_device_signal(address, MANAGER_CONNECT_SIGNAL, 4);
            assert_eq!(manager.calls, [(1, 4), (2, 7), (3, 7), (2, 4), (3, 4)]);
            assert_eq!(manager.cursor, 0);
            manager.calls.clear();
            emit_device_signal(address, MANAGER_CONNECT_SIGNAL, 9);
            assert_eq!(manager.calls, [(2, 9)]);
            assert_eq!((manager.cursor, manager.first), (0xdead_beef, 0));
        }
    }
}
