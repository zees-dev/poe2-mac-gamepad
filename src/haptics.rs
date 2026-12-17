//! Supply just the missing output device. The game owns effect selection,
//! player routing, settings, strength, spatial updates and stop requests.
use crate::layout::{Haptics, Layout};
use crate::{
    pad,
    patch::*,
    wave::{self, Wave},
    SESSION,
};
use std::{collections::HashMap, ffi::c_void, mem, ptr, slice};

extern "C" {
    fn PadHaptics(controller: *const c_void) -> bool;
    fn PadPlay(
        controller: *const c_void,
        key: usize,
        levels: *const [f32; 2],
        count: usize,
        duration: f64,
        looping: bool,
        intensity: f32,
        pan: f32,
    );
    fn PadUpdate(key: usize, intensity: f32, pan: f32);
    fn PadStopEffect(key: usize);
}

#[derive(Default)]
pub(crate) struct Output {
    active: bool,
    waves: HashMap<Vec<u32>, Wave>,
}

impl Output {
    // SAFETY: verified image, live player manager, main thread between updates.
    pub(crate) unsafe fn sync(&mut self, image: &Layout, active: bool) {
        let Some(haptics) = &image.haptics else {
            return;
        };
        let controller = if active { pad::active() } else { ptr::null() };
        // SAFETY: Pad.m retains the current controller. The client owns the
        // inline listener and its owner until it removes the listener.
        unsafe {
            self.active = false;
            if !PadHaptics(controller) {
                return;
            }
            let signal = (image.players + PLAY_HAPTIC_OFFSET) as *const HapticSignal;
            let Some(slot) = output_slot(haptics, signal) else {
                return;
            };
            if slot.read().is_null() {
                install(image, haptics, slot);
            }
            // Only our device has these callbacks. Leave foreign outputs opaque.
            self.active = true;
        }
    }
}

// SAFETY: the play signal belongs to the verified player manager. Subscription
// changes and the owner lifetime are serialized with the main frame update.
unsafe fn output_slot(
    image: &Haptics,
    signal: *const HapticSignal,
) -> Option<*mut *mut HapticBackend> {
    unsafe {
        let first = &raw const (*signal).inline;
        if (*signal).dispatch != 0
            || (*signal).first != first
            || (*first).methods != image.haptic_methods
            || (*first).callback != image.play_haptic
            || (*first).adjustment != 0
        {
            return None;
        }
        let owner = (*first).owner;
        if owner == 0 || (owner as *const usize).read() != image.haptic_owner_methods {
            return None;
        }
        Some((owner + HAPTIC_BACKEND_OFFSET) as *mut *mut HapticBackend)
    }
}

// SAFETY: only a vacant backend on the verified owner. The native lookup
// returns a retained row through arm64's indirect result register. The client
// releases all three handles and frees the block in its own destructor.
unsafe fn install(image: &Layout, haptics: &Haptics, slot: *mut *mut HapticBackend) {
    unsafe {
        let registry: unsafe extern "C" fn() -> usize = mem::transmute(haptics.resources);
        let load: unsafe extern "C" fn(
            usize,
            usize,
            usize,
            &[usize; 2],
            usize,
            usize,
            bool,
        ) -> usize = mem::transmute(haptics.haptic_table);
        let find: unsafe extern "C" fn(*const u32, usize, &usize) -> NativeResult =
            mem::transmute(haptics.find_haptic);
        let release: unsafe extern "C" fn(usize) = mem::transmute(image.release_image);
        let alloc: unsafe extern "C" fn(usize) -> *mut HapticBackend =
            mem::transmute(image.allocate);
        let path = [haptics.haptic_path, HAPTIC_PATH_LEN];
        let table = load(
            registry(),
            path[0],
            path[1],
            &path,
            haptics.haptic_loaders[0],
            haptics.haptic_loaders[1],
            true,
        );
        if table == 0 {
            return;
        }
        let health = HEALTH_ROWS.map(|id| {
            let key: Vec<u32> = id.chars().map(u32::from).collect();
            let row = find(key.as_ptr(), key.len(), &table);
            Effect {
                row: row.words[0].assume_init() as *const HapticRow,
                resource: row.words[1].assume_init(),
            }
        });
        release(table);
        let backend = if slot.read().is_null()
            && health.iter().all(|e| !e.row.is_null() && e.resource != 0)
        {
            alloc(mem::size_of::<HapticBackend>())
        } else {
            ptr::null_mut()
        };
        if backend.is_null() {
            for e in health {
                if e.resource != 0 {
                    release(e.resource);
                }
            }
            return;
        }
        backend.write(HapticBackend {
            health,
            outputs: [&raw const (*backend).device, ptr::null()],
            device: OutputDevice {
                methods: &METHODS,
                gain: 1.0,
            },
        });
        slot.write(backend);
    }
}

// SAFETY: path is a borrowed, null-terminated UTF-32 asset name from a live row.
// Only the decoded envelope survives the call. Release both native allocations.
unsafe fn waveform(output: &mut Output, path: *const u32) -> Option<&Wave> {
    if path.is_null() || !path.is_aligned() {
        return None;
    }
    unsafe {
        let len = (0..256).find(|&i| path.add(i).read() == 0)?;
        let name = slice::from_raw_parts(path, len);
        if !name
            .iter()
            .copied()
            .take(HAPTIC_FOLDER.len())
            .eq(HAPTIC_FOLDER.bytes().map(u32::from))
            || name.windows(2).any(|s| s == [46, 46])
        {
            return None;
        }
        if output.waves.contains_key(name) {
            return output.waves.get(name);
        }
        let image = crate::layout::LAYOUT.get()?;
        let haptics = image.haptics.as_ref()?;
        let filesystem: unsafe extern "C" fn() -> usize = mem::transmute(haptics.file_system);
        let key: unsafe extern "C" fn(&mut usize, &[usize; 2]) -> usize =
            mem::transmute(haptics.file_key);
        let read: unsafe extern "C" fn(usize, &usize) -> Asset = mem::transmute(haptics.read_file);
        let free: unsafe extern "C" fn(*mut u8) = mem::transmute(haptics.free_asset_bytes);
        let free_string: unsafe extern "C" fn(usize) = mem::transmute(image.release_label);
        let mut hash = 0;
        key(&mut hash, &[path as usize, len]);
        let file = read(filesystem(), &hash);
        let size = (file.end as usize).wrapping_sub(file.begin as usize);
        let wave = if file.ok != 0 && !file.begin.is_null() && size <= MAX_HAPTIC_BYTES {
            wave::decode(slice::from_raw_parts(file.begin, size))
        } else {
            None
        };
        if !file.begin.is_null() {
            free(file.begin);
        }
        if (file.message.as_ptr() as *const i8)
            .add(LABEL_TAG_OFFSET)
            .read()
            < 0
        {
            free_string(file.message[0].assume_init());
        }
        Some(output.waves.entry(name.to_vec()).or_insert(wave?))
    }
}

// SAFETY: device callbacks borrow the row handle and parameters for this call.
// Only the main thread has an active session. Nested calls skip playback.
unsafe extern "C" fn play(_: usize, event: *const Effect, params: *const HapticParams) {
    if event.is_null() || params.is_null() {
        return;
    }
    let _ = SESSION.try_with(|session| {
        let Ok(mut session) = session.try_borrow_mut() else {
            return;
        };
        let output = &mut session.haptics;
        if !output.active {
            return;
        }
        unsafe {
            let Some(row) = (*event).row.as_ref() else {
                return;
            };
            let Some(wave) = waveform(output, row.path) else {
                return;
            };
            let intensity = (*params).intensity * row.gain;
            PadPlay(
                pad::active(),
                row as *const _ as usize,
                wave.levels.as_ptr(),
                wave.levels.len(),
                wave.duration,
                row.looping != 0,
                intensity,
                (*params).pan,
            );
        }
    });
}

unsafe extern "C" fn update(_: usize, event: *const Effect, intensity: f32, pan: f32) {
    // SAFETY: the game holds a live event for the duration of this call.
    unsafe {
        if let Some(row) = event.as_ref().and_then(|e| e.row.as_ref()) {
            PadUpdate(row as *const _ as usize, intensity * row.gain, pan);
        }
    }
}

unsafe extern "C" fn stop(_: usize, event: *const Effect) {
    // SAFETY: the row address is an opaque identity and never retained as a reference.
    unsafe {
        if let Some(e) = event.as_ref() {
            if !e.row.is_null() {
                PadStopEffect(e.row as usize);
            }
        }
    }
}

extern "C" fn reset(_: usize, _: u32) {
    // SAFETY: the native cleanup calls both channels. Stopping all is idempotent.
    unsafe { PadStopEffect(0) }
}

extern "C" fn destroy(_: usize) {
    reset(0, 0)
}

static METHODS: OutputMethods = OutputMethods {
    destroy,
    delete: destroy,
    unused: [0; 2],
    play,
    update,
    stop,
    reset,
};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn require_the_native_listener_and_owner() {
        let image = Haptics {
            haptic_owner_methods: 1,
            haptic_methods: 2,
            play_haptic: 3,
            ..Haptics::default()
        };
        let mut owner = [0usize; HAPTIC_BACKEND_OFFSET / mem::size_of::<usize>() + 1];
        owner[0] = image.haptic_owner_methods;
        let owner = owner.as_mut_ptr();
        // SAFETY: synthetic inline signal with space for the owner and device slot.
        unsafe {
            let mut signal = HapticSignal {
                dispatch: 0,
                first: ptr::null(),
                inline: HapticListener {
                    methods: image.haptic_methods,
                    owner: owner as usize,
                    callback: image.play_haptic,
                    adjustment: 0,
                },
            };
            assert!(output_slot(&image, &signal).is_none());
            signal.first = &raw const signal.inline;
            assert_eq!(
                output_slot(&image, &signal),
                Some(owner.byte_add(HAPTIC_BACKEND_OFFSET).cast())
            );
            signal.inline.callback = 0;
            assert!(output_slot(&image, &signal).is_none());
            signal.inline.callback = image.play_haptic;
            owner.write(0);
            assert!(output_slot(&image, &signal).is_none());
        }
    }
}
