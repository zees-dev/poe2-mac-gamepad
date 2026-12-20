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

#[cfg(test)]
use tests::{PadHaptics, PadPlay, PadStopEffect, PadUpdate};

#[cfg(not(test))]
extern "C" {
    fn PadHaptics(player: usize, controller: *const c_void) -> bool;
    fn PadPlay(
        player: usize,
        controller: *const c_void,
        key: usize,
        levels: *const [f32; 2],
        count: usize,
        duration: f64,
        looping: bool,
        intensity: f32,
        pan: f32,
    );
    fn PadUpdate(player: usize, key: usize, intensity: f32, pan: f32);
    fn PadStopEffect(player: usize, key: usize);
}

#[derive(Default)]
pub(crate) struct Output {
    active: [bool; MAX_LOCAL_PLAYERS],
    controllers: [*const c_void; MAX_LOCAL_PLAYERS],
    waves: HashMap<Vec<u32>, Wave>,
}

impl Output {
    // SAFETY: verified image, live player manager, main thread between updates.
    pub(crate) unsafe fn sync(
        &mut self,
        image: &Layout,
        active_mode: bool,
        ids: [u32; MAX_LOCAL_PLAYERS],
    ) {
        let Some(haptics) = &image.haptics else {
            return;
        };
        // SAFETY: Pad.m retains each listed controller. Null tells its player
        // pool to stop even if the other player's controller remains active.
        unsafe {
            for (player, id) in ids.into_iter().enumerate() {
                let controller = if active_mode && id != 0 {
                    pad::handle_of(id)
                } else {
                    ptr::null()
                };
                self.controllers[player] = controller;
                self.active[player] = PadHaptics(player, controller) && !controller.is_null();
            }
            if !self.active.contains(&true) {
                return;
            }
            let signal = (image.players + PLAY_HAPTIC_OFFSET) as *const HapticSignal;
            let Some(slot) = output_slot(haptics, signal) else {
                self.active.fill(false);
                return;
            };
            if slot.read().is_null() {
                install(image, haptics, slot);
            }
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
        initialize(backend, health);
        slot.write(backend);
    }
}

// SAFETY: backend is the final aligned allocation. Both embedded addresses
// must remain stable until the client destroys the enclosing backend.
unsafe fn initialize(backend: *mut HapticBackend, health: [Effect; 3]) {
    unsafe {
        backend.write(HapticBackend {
            health,
            outputs: [
                &raw const (*backend).devices[0],
                &raw const (*backend).devices[1],
            ],
            volumes: [1.0, 1.0],
            _reserved: 0,
            devices: std::array::from_fn(|player| OutputDevice {
                methods: &METHODS,
                gain: 1.0,
                _pad: 0,
                player,
            }),
        });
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

fn player_index(this: usize) -> Option<usize> {
    if this == 0 {
        return None;
    }
    // SAFETY: the client passes the live device owning this method table.
    let player = unsafe { (*(this as *const OutputDevice)).player };
    (player < MAX_LOCAL_PLAYERS).then_some(player)
}

// The native methods are installed only on embedded OutputDevices. Callbacks
// borrow the event for one call. Nested calls and inactive players skip playback.
fn with_active_player(this: usize, f: impl FnOnce(&mut Output, usize)) {
    let Some(player) = player_index(this) else {
        return;
    };
    let _ = SESSION.try_with(|session| {
        let Ok(mut session) = session.try_borrow_mut() else {
            return;
        };
        let output = &mut session.haptics;
        if output.active[player] && !output.controllers[player].is_null() {
            f(output, player);
        }
    });
}

unsafe extern "C" fn play(this: usize, event: *const Effect, params: *const HapticParams) {
    if event.is_null() || params.is_null() {
        return;
    }
    with_active_player(this, |output, player| unsafe {
        let controller = output.controllers[player];
        let Some(row) = (*event).row.as_ref() else {
            return;
        };
        let Some(wave) = waveform(output, row.path) else {
            return;
        };
        PadPlay(
            player,
            controller,
            row as *const _ as usize,
            wave.levels.as_ptr(),
            wave.levels.len(),
            wave.duration,
            row.looping != 0,
            (*params).intensity * row.gain,
            (*params).pan,
        );
    });
}

unsafe extern "C" fn update(this: usize, event: *const Effect, intensity: f32, pan: f32) {
    with_active_player(this, |_, player| unsafe {
        if let Some(row) = event.as_ref().and_then(|e| e.row.as_ref()) {
            PadUpdate(player, row as *const _ as usize, intensity * row.gain, pan);
        }
    });
}

unsafe extern "C" fn stop(this: usize, event: *const Effect) {
    let Some(player) = player_index(this) else {
        return;
    };
    // SAFETY: stopping an effect is always safe and idempotent, including after focus loss or teardown.
    unsafe {
        if let Some(e) = event.as_ref().filter(|e| !e.row.is_null()) {
            PadStopEffect(player, e.row as usize);
        }
    }
}

extern "C" fn reset(this: usize, _: u32) {
    let Some(player) = player_index(this) else {
        return;
    };
    // SAFETY: stopping all effects for one player is always safe and idempotent.
    unsafe { PadStopEffect(player, 0) }
}

extern "C" fn destroy(this: usize) {
    reset(this, 0)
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

    #[derive(Debug, PartialEq)]
    enum Call {
        Play(usize, usize, usize, f32),
        Update(usize, usize, f32),
        Stop(usize, usize),
    }
    thread_local! {
        static CALLS: std::cell::RefCell<Vec<Call>> = const { std::cell::RefCell::new(Vec::new()) };
    }

    #[allow(non_snake_case)]
    pub(super) unsafe extern "C" fn PadHaptics(_: usize, controller: *const c_void) -> bool {
        !controller.is_null()
    }
    #[allow(non_snake_case)]
    pub(super) unsafe extern "C" fn PadPlay(
        player: usize,
        controller: *const c_void,
        key: usize,
        _: *const [f32; 2],
        _: usize,
        _: f64,
        _: bool,
        intensity: f32,
        _: f32,
    ) {
        CALLS.with_borrow_mut(|calls| {
            calls.push(Call::Play(player, controller as usize, key, intensity))
        });
    }
    #[allow(non_snake_case)]
    pub(super) unsafe extern "C" fn PadUpdate(player: usize, key: usize, intensity: f32, _: f32) {
        CALLS.with_borrow_mut(|calls| calls.push(Call::Update(player, key, intensity)));
    }
    #[allow(non_snake_case)]
    pub(super) unsafe extern "C" fn PadStopEffect(player: usize, key: usize) {
        CALLS.with_borrow_mut(|calls| calls.push(Call::Stop(player, key)));
    }

    #[test]
    fn independent_player_outputs() {
        let mut path: Vec<u32> = "Audio/Haptics/test.wav".bytes().map(u32::from).collect();
        SESSION.with_borrow_mut(|session| {
            let output = &mut session.haptics;
            output.controllers = [11, 22].map(|n| n as *const c_void);
            output.active = [true, true];
            output.waves.insert(
                path.clone(),
                Wave {
                    levels: vec![[1., 0.]],
                    duration: 0.02,
                },
            );
        });
        path.push(0);
        let row = HapticRow {
            id: ptr::null(),
            path: path.as_ptr(),
            priority: 0,
            gain: 0.5,
            looping: 0,
            category: 0,
            extra: [0; 12],
        };
        let event = Effect {
            row: &row,
            resource: 0,
        };
        let key = event.row as usize;
        let params = HapticParams {
            intensity: 1.,
            pan: 0.,
            reserved: 0,
        };
        let mut storage = mem::MaybeUninit::<HapticBackend>::uninit();
        // SAFETY: initialize in place, keep the backend and event alive throughout dispatch.
        unsafe {
            initialize(storage.as_mut_ptr(), [event; 3]);
            let backend = storage.assume_init_mut();
            assert_eq!(backend.volumes, [1., 1.]);
            for (i, &device) in backend.outputs.iter().enumerate() {
                assert_eq!(device, &raw const backend.devices[i]);
                let methods = (*device).methods;
                let this = device as usize;
                (methods.play)(this, &event, &params);
                (methods.update)(this, &event, 0.5, 0.);
                (methods.stop)(this, &event);
                (methods.reset)(this, 0);
                (methods.destroy)(this);
                SESSION.with_borrow_mut(|session| session.haptics.active[i] = false);
                (methods.play)(this, &event, &params);
                (methods.update)(this, &event, 1., 0.);
                (methods.stop)(this, &event);
                (methods.reset)(this, 0);
                assert_eq!(
                    CALLS.take(),
                    [
                        Call::Play(i, [11, 22][i], key, 0.5),
                        Call::Update(i, key, 0.25),
                        Call::Stop(i, key),
                        Call::Stop(i, 0),
                        Call::Stop(i, 0),
                        Call::Stop(i, key),
                        Call::Stop(i, 0),
                    ]
                );
            }
            backend.devices[0].player = MAX_LOCAL_PLAYERS;
            reset(backend.outputs[0] as usize, 0);
            reset(0, 0);
            assert!(CALLS.take().is_empty());
        }
    }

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
