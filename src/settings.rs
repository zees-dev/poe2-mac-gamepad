use crate::layout::Layout;
use crate::patch::*;
use crate::provider::SlotFrame;
use std::ffi::c_void;
use std::mem;
use std::ptr;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::OnceLock;

static CHANGE_METHODS: OnceLock<[usize; METHOD_LISTENER_SLOTS]> = OnceLock::new();

// The client decides whether to switch, releases the pad and restores its last keyboard mode.
// SAFETY: call on the main thread of the verified image while its player manager is live.
pub(crate) unsafe fn return_to_keyboard(image: &Layout) {
    // SAFETY: borrow the current client only for this call. Check its table and slot first.
    unsafe {
        let client = read_ptr(image.client as *const c_void, 0);
        let methods = image.client_methods;
        if has_type(client, image.client_methods)
            && read_usize(methods as *const c_void, KEYBOARD_METHOD_OFFSET)
                == image.return_to_keyboard
        {
            let leave: unsafe extern "C" fn(*mut c_void) -> bool =
                mem::transmute(image.return_to_keyboard);
            leave(client);
        }
    }
}

#[derive(Default)]
pub(crate) struct Settings {
    hud_prompt: u32,
    last_mode: i32,
    last_devices: u64,
}

// Each seat has a fixed ID. Zero means absent, 1..4 encode the Apple family.
// Player assignments use separate bytes, including zero for unassigned.
fn devices_signature(now: &[SlotFrame; MAX_PADS], p1: Option<u32>, p2: Option<u32>) -> u64 {
    let players = (u64::from(p1.unwrap_or(0)) << 8) | u64::from(p2.unwrap_or(0));
    now.iter().fold(players, |bits, f| {
        (bits << 4)
            | if f.id == 0 {
                0
            } else {
                1 + u64::from(f.family & 3)
            }
    })
}

impl Settings {
    pub(crate) fn invalidate(&mut self) {
        self.last_mode = 0;
    }

    /// Synchronizes the in-game HUD scheme and the native Input settings tab
    /// with the current input mode, devices and player assignments.
    ///
    /// # Safety
    ///
    /// The resolved addresses must belong to the running image. Call on the main thread
    /// while the client's state and input managers are initialized.
    pub(crate) unsafe fn sync(
        &mut self,
        image: &Layout,
        mode: i32,
        now: &[SlotFrame; MAX_PADS],
        p1: Option<u32>,
        p2: Option<u32>,
    ) {
        // SAFETY: `image.states` is the client's static state-manager pointer slot.
        let states = unsafe { read_ptr(image.states as *const c_void, 0) };
        if !states.is_null() && (mode == CONTROLLER || mode == WASD || mode == MOUSE) {
            // SAFETY: Non-null `states` holds the current state pointer at `STATES_IN_GAME_OFFSET`;
            // the three function offsets are verified entry points on this build.
            unsafe {
                let state = read_ptr(states, STATES_IN_GAME_OFFSET);
                // Keep the controller HUD while P1 waits for reconnect, even after a zone change.
                let wanted = if mode == CONTROLLER {
                    now.iter()
                        .find(|f| f.id != 0 && Some(f.id) == p1)
                        .map_or_else(|| self.hud_prompt.max(PROMPTS[0]), |f| f.art)
                } else {
                    0
                };
                let is_top: unsafe extern "C" fn(*mut c_void) -> bool =
                    mem::transmute(image.is_top_state as *const ());
                let can_switch: unsafe extern "C" fn(*mut c_void) -> bool =
                    mem::transmute(image.can_switch_scheme as *const ());
                let build_scheme: unsafe extern "C" fn(*mut c_void, i32) -> NativeResult =
                    mem::transmute(image.build_scheme as *const ());
                self.sync_hud(image, state, wanted, is_top, can_switch, build_scheme);
            }
        }

        // Follow the manager's current subscription. A scene change destroys the tab.
        // SAFETY: `image.manager + MANAGER_LISTENER_OFFSET` holds the active tab listener pointer.
        let listener = unsafe { read_ptr(image.manager as *const c_void, MANAGER_LISTENER_OFFSET) }
            .cast::<Listener>();
        // SAFETY: `has_type` checks non-null and exact `image.tab_listener` vtable before reading `owner`.
        if !unsafe { has_type(listener.cast::<c_void>(), image.tab_listener) } {
            self.last_mode = 0;
            return;
        }
        // SAFETY: Verified `TabListener` owns a valid `owner` pointer field.
        let tab = unsafe { ptr::read_unaligned(ptr::addr_of!((*listener).owner)) };
        // SAFETY: `has_type` checks non-null and exact `image.input_tab` vtable.
        if !unsafe { has_type(tab, image.input_tab) } {
            self.last_mode = 0;
            return;
        }

        // SAFETY: Verified `InputTab` holds its method picker pointer at `INPUT_TAB_PICKER_OFFSET`.
        let picker = unsafe { read_ptr(tab, INPUT_TAB_PICKER_OFFSET) };
        if !unsafe { has_type(picker, image.method_picker) } {
            return;
        }

        // SAFETY: Verified `MethodPicker` stores its option vector begin/end pointers at these offsets.
        let items_begin = unsafe { read_usize(picker, PICKER_ITEMS_BEGIN_OFFSET) };
        let items_end = unsafe { read_usize(picker, PICKER_ITEMS_END_OFFSET) };
        let Some(bytes) = items_end.checked_sub(items_begin) else {
            return;
        };
        if bytes == PICKER_TWO_ROW_BYTES {
            // Observe keyboard choices even before hotplug. The native picker
            // disables its Controller row while the provider has no devices.
            // SAFETY: `tab` and `picker` passed exact vtable checks above.
            if !unsafe { add_controller(image, tab, picker) } {
                return;
            }
            self.last_mode = 0;
        } else if bytes != PICKER_THREE_ROW_BYTES {
            return;
        }

        let devices = devices_signature(now, p1, p2);
        if mode == self.last_mode && devices == self.last_devices {
            return;
        }
        self.last_mode = mode;
        self.last_devices = devices;

        // SAFETY: `image.select_row`, `image.refresh_devices`, and `image.refresh_input` match the client's ABI;
        // no Rust references to game objects or `self` are reachable from reentrant `change`.
        unsafe {
            let select_row: unsafe extern "C" fn(*mut c_void, usize) -> bool =
                mem::transmute(image.select_row as *const ());
            let refresh_devices: unsafe extern "C" fn(*mut c_void) =
                mem::transmute(image.refresh_devices as *const ());
            refresh_devices(tab);
            if mode == CONTROLLER {
                let _ = select_row(picker, CONTROLLER_ROW);
                controller_controls(image, tab);
            } else if mode == MOUSE || mode == WASD {
                let refresh_input: unsafe extern "C" fn(*mut c_void) =
                    mem::transmute(image.refresh_input as *const ());
                let row = if mode == WASD { WASD_ROW } else { MOUSE_ROW };
                let _ = select_row(picker, row);
                refresh_input(tab);
            }
        }
    }

    // The world has a second, pinned layout. Its preference reader only returns
    // keyboard modes on Mac. Keep the controller HUD alive under overlays too:
    // the pause menu still refers to the underlying HUD while it is open.
    unsafe fn sync_hud(
        &mut self,
        image: &Layout,
        state: *mut c_void,
        wanted: u32,
        top: unsafe extern "C" fn(*mut c_void) -> bool,
        can_switch: unsafe extern "C" fn(*mut c_void) -> bool,
        build: unsafe extern "C" fn(*mut c_void, i32) -> NativeResult,
    ) {
        // SAFETY: the state is borrowed from the verified client between frames.
        if !unsafe { in_world(image, state) } {
            self.hud_prompt = 0;
            return;
        }
        let Some(ui_scheme) = (unsafe { ready_scheme(state) }) else {
            return;
        };
        if !matches!(ui_scheme, SCHEME_KEYBOARD | SCHEME_GAMEPAD) {
            return;
        }
        let gamepad = ui_scheme == SCHEME_GAMEPAD;
        let expected_handler = if gamepad {
            image.controller_handler
        } else {
            image.keyboard_handler
        };
        // Validate the entire active set before replacing either handler.
        let count = unsafe { player_count(state) };
        let mut handlers = [ptr::null_mut(); MAX_LOCAL_PLAYERS];
        for (i, handler) in handlers[..count].iter_mut().enumerate() {
            // SAFETY: the verified state owns one handler per local player.
            *handler = unsafe { player_handler(state, i) };
            let hooked = gamepad
                && CONTROLLER_JOB
                    .get()
                    .is_some_and(|job| unsafe { has_type(*handler, job.address_point()) });
            if !hooked && !unsafe { has_type(*handler, expected_handler) } {
                return;
            }
        }

        if gamepad {
            // SAFETY: Refreshing the controller HUD timeout keeps it alive under overlays.
            unsafe { write_f32(state, IN_GAME_DELAY_OFFSET, HUD_REBUILD_DELAY) };
        }
        // SAFETY: Non-null pending build future means a scheme swap is already in flight.
        if !unsafe { read_ptr(state, IN_GAME_PENDING_BUILD_OFFSET) }.is_null() {
            return;
        }
        if gamepad {
            for &handler in &handlers[..count] {
                // SAFETY: between frame jobs, only replace the verified native table.
                if unsafe { has_type(handler, image.controller_handler) } {
                    unsafe { install_controller_update(image, handler) };
                }
            }
            if self.hud_prompt == 0 {
                self.hud_prompt = wanted;
            }
        } else {
            self.hud_prompt = 0;
        }
        // A solo scheme build would replace both local players' handlers.
        if count > 1 || (gamepad == (wanted != 0) && self.hud_prompt == wanted) {
            return;
        }
        // SAFETY: `top` and `can_switch` expect a verified `InGameState` pointer.
        if !unsafe { top(state) && can_switch(state) } {
            return;
        }

        // Queue one native build. The client consumes the returned future and
        // swaps both handlers and the HUD together. No saved setting is written here.
        // SAFETY: `build` returns the 24-byte future handle via arm64's x8 indirect result.
        let scheme = if wanted == 0 {
            SCHEME_KEYBOARD
        } else {
            SCHEME_GAMEPAD
        };
        let job = unsafe { build(state, i32::from(scheme)) };
        // Only the handle word is initialized on all return paths.
        let future = unsafe { job.words[RESULT_PRIMARY_WORD].assume_init() };
        if future == 0 {
            return;
        }
        // SAFETY: Storing the non-null build future hands ownership back to `InGameState`.
        unsafe {
            write_usize(state, IN_GAME_PENDING_BUILD_OFFSET, future);
            write_f32(state, IN_GAME_DELAY_OFFSET, HUD_REBUILD_DELAY);
        }
        self.hud_prompt = wanted;
    }
}

// SAFETY: state comes from the verified state manager for this update.
unsafe fn in_world(image: &Layout, state: *mut c_void) -> bool {
    unsafe {
        has_type(state, image.in_game)
            && read_u8(state, IN_GAME_READY_OFFSET) != 0
            && !read_ptr(state, IN_GAME_WORLD_OFFSET).is_null()
    }
}

// SAFETY: the verified state manager is read between frame jobs.
pub(crate) unsafe fn coop_in_world(image: &Layout) -> bool {
    unsafe {
        let states = read_ptr(image.states as *const c_void, 0);
        if states.is_null() {
            return false;
        }
        let state = read_ptr(states, STATES_IN_GAME_OFFSET);
        in_world(image, state) && player_count(state) > 1
    }
}

unsafe fn player_count(state: *mut c_void) -> usize {
    unsafe { read_usize(state, IN_GAME_PLAYERS_OFFSET) }.clamp(1, MAX_LOCAL_PLAYERS)
}

unsafe fn player_handler(state: *mut c_void, i: usize) -> *mut c_void {
    unsafe { read_ptr(state, IN_GAME_HANDLER_OFFSET + i * IN_GAME_HANDLER_STRIDE) }
}

// SAFETY: the world owns the UI. The scheme is uninitialized until ready.
unsafe fn ready_scheme(state: *mut c_void) -> Option<u8> {
    unsafe {
        let ui = read_ptr(state, IN_GAME_UI_OFFSET);
        (!ui.is_null() && read_u8(ui, UI_READY_OFFSET) == READY)
            .then(|| read_u8(ui, UI_SCHEME_OFFSET))
    }
}

struct ControllerJob {
    table: [usize; VTABLE_PREFIX + CONTROLLER_METHODS],
}

impl ControllerJob {
    fn address_point(&self) -> usize {
        self.table[VTABLE_PREFIX..].as_ptr() as usize
    }
}

static CONTROLLER_JOB: OnceLock<ControllerJob> = OnceLock::new();

// SAFETY: called between frame jobs on the verified player's controller handler.
// Keep the replacement table for the process lifetime, never the handler.
unsafe fn install_controller_update(image: &Layout, handler: *mut c_void) {
    let original = image.controller_handler;
    // SAFETY: the verified table has two ABI header words before the
    // address point and 40 methods after it. Copy both parts together.
    unsafe {
        let start = (original as *const usize).sub(VTABLE_PREFIX);
        let table = &*start.cast::<[usize; VTABLE_PREFIX + CONTROLLER_METHODS]>();
        let index = VTABLE_PREFIX + CONTROLLER_UPDATE_SLOT;
        if table[index] != image.controller_update {
            return;
        }
        let job = CONTROLLER_JOB.get_or_init(|| {
            let mut table = *table;
            table[index] = update_controller as *const () as usize;
            ControllerJob { table }
        });
        let _ = AtomicUsize::from_ptr(handler.cast()).compare_exchange(
            original,
            job.address_point(),
            Ordering::Release,
            Ordering::Relaxed,
        );
    }
}

unsafe extern "C" fn update_controller(handler: *mut c_void, input: *mut c_void, dt: f32) {
    let Some(image) = crate::layout::LAYOUT.get() else {
        return;
    };
    // SAFETY: the game can schedule successive input jobs on different threads.
    // The job owns the handler for the call. Never access the main-thread session here.
    unsafe {
        let update: unsafe extern "C" fn(*mut c_void, *mut c_void, f32) =
            mem::transmute(image.controller_update);
        let mode: unsafe extern "C" fn() -> i32 = mem::transmute(image.current_mode);
        let top: unsafe extern "C" fn(*mut c_void) -> bool = mem::transmute(image.is_top_state);
        let states = read_ptr(image.states as *const c_void, 0);
        if states.is_null() {
            return update(handler, input, dt);
        }
        let state = read_ptr(states, STATES_IN_GAME_OFFSET);
        controller_frame(image, state, handler, mode(), top, || {
            update(handler, input, dt)
        });
    }
}

// The Mac preference reader can never return Controller. The native dispatcher
// treats that mismatch as a pending layout change and discards bound actions.
// Use its no-preference path only for the stable controller input job. Bindings
// are read through the handler's own settings pointer, which stays intact.
unsafe fn controller_frame(
    image: &Layout,
    state: *mut c_void,
    handler: *mut c_void,
    mode: i32,
    top: unsafe extern "C" fn(*mut c_void) -> bool,
    update: impl FnOnce(),
) {
    // SAFETY: the player input job visits each handler in order. The other known
    // preference readers run outside it (docs/patches.md). Keep no Rust
    // reference to the slot across the native callback.
    unsafe {
        if mode != CONTROLLER
            || !in_world(image, state)
            || handler.is_null()
            || !(0..player_count(state)).any(|i| player_handler(state, i) == handler)
            || !read_ptr(state, IN_GAME_PENDING_BUILD_OFFSET).is_null()
            || ready_scheme(state) != Some(SCHEME_GAMEPAD)
            || !top(state)
        {
            return update();
        }
        let settings = image.settings_instance;
        if read_usize(state, IN_GAME_SETTINGS_OFFSET) != settings {
            return update();
        }
        write_usize(state, IN_GAME_SETTINGS_OFFSET, 0);
        update();
        if read_usize(state, IN_GAME_SETTINGS_OFFSET) == 0 {
            write_usize(state, IN_GAME_SETTINGS_OFFSET, settings);
        }
    }
}

unsafe fn read_ptr(object: *const c_void, offset: usize) -> *mut c_void {
    // SAFETY: Caller guarantees `object + offset` is readable for a pointer-sized word.
    unsafe { ptr::read_unaligned(object.cast::<u8>().add(offset).cast::<*mut c_void>()) }
}

unsafe fn read_usize(object: *const c_void, offset: usize) -> usize {
    // SAFETY: Caller guarantees `object + offset` is readable for a `usize`.
    unsafe { ptr::read_unaligned(object.cast::<u8>().add(offset).cast::<usize>()) }
}

unsafe fn read_u8(object: *const c_void, offset: usize) -> u8 {
    // SAFETY: Caller guarantees `object + offset` is readable for one byte.
    unsafe { ptr::read(object.cast::<u8>().add(offset)) }
}

unsafe fn write_usize(object: *mut c_void, offset: usize, value: usize) {
    // SAFETY: Caller guarantees `object + offset` is writable for a `usize`.
    unsafe { ptr::write_unaligned(object.cast::<u8>().add(offset).cast::<usize>(), value) }
}

unsafe fn write_f32(object: *mut c_void, offset: usize, value: f32) {
    // SAFETY: Caller guarantees `object + offset` is writable for an `f32`.
    unsafe { ptr::write_unaligned(object.cast::<u8>().add(offset).cast::<f32>(), value) }
}

unsafe fn has_type(ptr: *const c_void, table: usize) -> bool {
    if ptr.is_null() {
        return false;
    }
    // SAFETY: Non-null C++ object carries its vtable pointer at offset 0.
    unsafe { read_usize(ptr, 0) == table }
}

unsafe fn chosen(image: &Layout, picker: *mut c_void) -> i32 {
    if picker.is_null() {
        return 0;
    }
    // SAFETY: `image.selected` returns a pointer to the picker's selected `TaggedMode` or null.
    let entry = unsafe {
        let selected: unsafe extern "C" fn(*mut c_void) -> *const TaggedMode =
            mem::transmute(image.selected as *const ());
        selected(picker)
    };
    if entry.is_null() {
        return 0;
    }
    // SAFETY: Non-null `entry` points to a valid `TaggedMode` owned by the picker.
    let kind = unsafe { ptr::read_unaligned(ptr::addr_of!((*entry).kind)) };
    if kind == image.method_tag {
        i32::from(unsafe { ptr::read_unaligned(ptr::addr_of!((*entry).value)) })
    } else {
        0
    }
}

unsafe extern "C" fn change(listener: *mut Listener) {
    if listener.is_null() {
        return;
    }
    let Some(image) = crate::layout::LAYOUT.get() else {
        return;
    };
    // SAFETY: `listener` is a live `MethodListener` whose `owner` is the `InputTab`.
    let owner = unsafe { ptr::read_unaligned(ptr::addr_of!((*listener).owner)) };
    let picker = if owner.is_null() {
        ptr::null_mut()
    } else {
        // SAFETY: Non-null `owner` is the `InputTab` owning its picker at `INPUT_TAB_PICKER_OFFSET`.
        unsafe { read_ptr(owner, INPUT_TAB_PICKER_OFFSET) }
    };
    // SAFETY: `image` and `picker` come from the verified client instance.
    let selected = unsafe { chosen(image, picker) };
    // Saving "gamepad" would fall through to the Mac parser's mouse default.
    if selected == CONTROLLER {
        crate::choose_input(CONTROLLER);
    } else {
        // SAFETY: `image.change_method` is the original slot-4 handler for `MethodListener`.
        unsafe {
            let change_method: unsafe extern "C" fn(*mut Listener) =
                mem::transmute(image.change_method as *const ());
            change_method(listener);
        }
        if selected == MOUSE || selected == WASD {
            crate::choose_input(selected);
        }
    }
}

unsafe fn observe_choice(image: &Layout, tab: *mut c_void, picker: *mut c_void) -> bool {
    // SAFETY: `image.get_signal` returns a 24-byte handle via arm64 x8; `image.release_signal` releases it.
    let (get_signal, release_signal) = unsafe {
        let get_signal: unsafe extern "C" fn(*mut c_void, i32) -> NativeResult =
            mem::transmute(image.get_signal as *const ());
        let release_signal: unsafe extern "C" fn(*mut NativeResult) =
            mem::transmute(image.release_signal as *const ());
        (get_signal, release_signal)
    };

    // SAFETY: `picker + PICKER_SIGNAL_OFFSET` is the picker's selection-change signal container.
    let mut signal = unsafe {
        get_signal(
            picker
                .cast::<u8>()
                .add(PICKER_SIGNAL_OFFSET)
                .cast::<c_void>(),
            PICKER_SIGNAL_INDEX,
        )
    };
    let signal_ptr = unsafe { signal.words[RESULT_PRIMARY_WORD].assume_init() } as *const c_void;
    let listener = if signal_ptr.is_null() {
        ptr::null_mut()
    } else {
        // SAFETY: Non-null signal slot holds its target listener at `SIGNAL_LISTENER_OFFSET`.
        unsafe { read_ptr(signal_ptr, SIGNAL_LISTENER_OFFSET) }.cast::<Listener>()
    };
    // SAFETY: `has_type` verifies non-null `image.method_listener` before reading `owner`.
    let valid = unsafe { has_type(listener.cast::<c_void>(), image.method_listener) }
        && unsafe { ptr::read_unaligned(ptr::addr_of!((*listener).owner)) } == tab;
    if valid {
        let table = CHANGE_METHODS.get_or_init(|| {
            let src = image.method_listener as *const [usize; METHOD_LISTENER_SLOTS];
            // SAFETY: Verified `image.method_listener` vtable has at least `METHOD_LISTENER_SLOTS` words.
            let mut methods = unsafe { ptr::read_unaligned(src) };
            methods[METHOD_LISTENER_CHANGE_SLOT] = change as *const () as usize;
            methods
        });
        // SAFETY: `table` points to `'static` `OnceLock` storage; `listener` is verified writable.
        unsafe {
            ptr::write_unaligned(
                ptr::addr_of_mut!((*listener).methods),
                table.as_ptr() as usize,
            );
        }
    }
    // SAFETY: `signal` was returned by `image.get_signal` and must always be released.
    unsafe { release_signal(&raw mut signal) };
    valid
}

unsafe fn add_controller(image: &Layout, tab: *mut c_void, picker: *mut c_void) -> bool {
    // SAFETY: `image.item` returns a pointer to the requested `TaggedMode` entry.
    let item: unsafe extern "C" fn(*mut c_void, usize) -> *const TaggedMode =
        unsafe { mem::transmute(image.item as *const ()) };
    let first = unsafe { item(picker, MOUSE_ROW) };
    let second = unsafe { item(picker, WASD_ROW) };
    // SAFETY: `has_type` checks non-null and exact `image.method_tag` before reading `value`.
    let valid = unsafe {
        has_type(first.cast::<c_void>(), image.method_tag)
            && has_type(second.cast::<c_void>(), image.method_tag)
            && i32::from(ptr::read_unaligned(ptr::addr_of!((*first).value))) == MOUSE
            && i32::from(ptr::read_unaligned(ptr::addr_of!((*second).value))) == WASD
            && observe_choice(image, tab, picker)
    };
    if !valid {
        return false;
    }

    // SAFETY: Verified client entry points for localization, row insertion, and string free.
    let (localize, add_method, release_label) = unsafe {
        let localize: unsafe extern "C" fn(u32) -> NativeResult =
            mem::transmute(image.localize as *const ());
        let add_method: unsafe extern "C" fn(
            *mut c_void,
            *mut NativeResult,
            *mut TaggedMode,
            bool,
            i32,
        ) -> usize = mem::transmute(image.add_method as *const ());
        let release_label: unsafe extern "C" fn(*mut c_void) =
            mem::transmute(image.release_label as *const ());
        (localize, add_method, release_label)
    };

    // SAFETY: `image.controller_label` holds the `u32` localization key for the Controller row.
    let label_id = unsafe { ptr::read_unaligned(image.controller_label as *const u32) };
    let mut title = unsafe { localize(label_id) };
    let mut value = TaggedMode {
        kind: image.method_tag,
        value: CONTROLLER as u8,
        space: [0; TAGGED_MODE_PAD],
    };
    let row = unsafe {
        add_method(
            picker,
            &raw mut title,
            &raw mut value,
            ADD_ENABLED,
            ADD_FLAGS,
        )
    };
    // SAFETY: `title` is a 24-byte libc++ string whose high tag bit marks heap storage.
    let label_tag = unsafe { ptr::read((&raw const title).cast::<i8>().add(LABEL_TAG_OFFSET)) };
    if label_tag < 0 {
        unsafe { release_label(title.words[RESULT_PRIMARY_WORD].assume_init() as *mut c_void) };
    }
    if row != CONTROLLER_ROW {
        return false;
    }

    // SAFETY: Verified client entry points and static 2-word icon path at `image.controller_icon`.
    unsafe {
        let load_image: unsafe extern "C" fn(usize, usize, i32) -> NativeResult =
            mem::transmute(image.load_image as *const ());
        let set_image: unsafe extern "C" fn(*mut c_void, usize, *mut NativeResult) =
            mem::transmute(image.set_image as *const ());
        let release_image: unsafe extern "C" fn(*mut c_void) =
            mem::transmute(image.release_image as *const ());

        let icon_path = image.controller_icon as *const c_void;
        let icon_ptr = read_usize(icon_path, 0);
        let icon_len = read_usize(icon_path, mem::size_of::<usize>());
        let mut image = load_image(icon_ptr, icon_len, IMAGE_FLAGS);
        set_image(picker, row, &raw mut image);
        let owner = image.words[IMAGE_CONTROL_WORD].assume_init() as *mut c_void;
        if !owner.is_null() {
            release_image(owner);
        }
    }
    true
}

// The tab has already built both sets of controls. Its refresh function reads
// the saved two-mode setting. Update visibility for the live controller mode.
unsafe fn controller_controls(image: &Layout, tab: *mut c_void) {
    // SAFETY: Verified client entry points for toggling controls and keyboard binding rows.
    let (show, hide_row) = unsafe {
        let show: unsafe extern "C" fn(*mut c_void, bool) =
            mem::transmute(image.show_control as *const ());
        let hide_row: unsafe extern "C" fn(*mut c_void, usize) =
            mem::transmute(image.hide_keyboard_row as *const ());
        (show, hide_row)
    };

    // SAFETY: `tab` is a verified `InputTab` storing controller control vector bounds here.
    let start = unsafe { read_ptr(tab, TAB_CONTROLLER_CONTROLS_BEGIN) }.cast::<*mut c_void>();
    let end = unsafe { read_ptr(tab, TAB_CONTROLLER_CONTROLS_END) }.cast::<*mut c_void>();
    let Some(bytes) = (end as usize).checked_sub(start as usize) else {
        return;
    };
    let ptr_size = mem::size_of::<*mut c_void>();
    if bytes > TAB_MAX_CONTROLLER_CONTROLS * ptr_size
        || bytes % ptr_size != 0
        || (start.is_null() && bytes != 0)
    {
        return;
    }

    for offset in TAB_HIDE_CONTROLS {
        // SAFETY: Verified `InputTab` control slot; non-null pointers are valid widgets.
        let control = unsafe { read_ptr(tab, offset) };
        if !control.is_null() {
            unsafe { show(control, false) };
        }
    }

    let count = bytes / ptr_size;
    for i in 0..count {
        // SAFETY: `start..end` is a bounded vector of `count` widget pointers; read by raw
        // pointer each step so no shared Rust slice borrow spans `show` calls.
        let control = unsafe { ptr::read_unaligned(start.add(i)) };
        if !control.is_null() {
            unsafe { show(control, true) };
        }
    }

    for offset in TAB_SHOW_CONTROLS {
        // SAFETY: Verified `InputTab` control slot; non-null pointers are valid widgets.
        let control = unsafe { read_ptr(tab, offset) };
        if !control.is_null() {
            unsafe { show(control, true) };
        }
    }

    for row in TAB_KEYBOARD_ROWS {
        // SAFETY: Each keyboard row slot has its active flag at `row + TAB_KEYBOARD_ROW_FLAG_DELTA`.
        if unsafe { read_u8(tab, row.wrapping_add(TAB_KEYBOARD_ROW_FLAG_DELTA)) } != 0 {
            let owner = unsafe { read_ptr(tab, TAB_KEYBOARD_ROW_OWNER) };
            let entry = unsafe { read_usize(tab, row) };
            unsafe { hide_row(owner, entry) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    extern "C" fn yes(_: *mut c_void) -> bool {
        true
    }
    extern "C" fn overlay(_: *mut c_void) -> bool {
        false
    }
    extern "C" fn build(_: *mut c_void, scheme: i32) -> NativeResult {
        let mut result = NativeResult {
            words: [mem::MaybeUninit::uninit(); RESULT_WORDS],
        };
        result.words[RESULT_PRIMARY_WORD].write(10 + scheme as usize);
        result
    }

    #[test]
    fn bound_actions_follow_the_live_controller_scheme() {
        let mut state = [0usize; 0x100];
        let mut ui = [0u8; UI_READY_OFFSET + 1];
        let mut table = [1usize; VTABLE_PREFIX + CONTROLLER_METHODS];
        table[..2].copy_from_slice(&[17, 23]);
        let original = table[2..].as_mut_ptr() as usize;
        extern "C" fn mode() -> i32 {
            CONTROLLER
        }
        unsafe extern "C" fn update(_: *mut c_void, input: *mut c_void, _: f32) {
            // Stand in for the native layout check. Count only accepted actions.
            let (state, accepted) = unsafe { &mut *input.cast::<(usize, usize)>() };
            if unsafe { read_usize(*state as *const c_void, IN_GAME_SETTINGS_OFFSET) } == 0 {
                *accepted += 1;
            }
        }
        static MANAGER: AtomicUsize = AtomicUsize::new(0);
        let mut states = [0usize; STATES_IN_GAME_OFFSET / size_of::<usize>() + 1];
        let image = Layout {
            states: MANAGER.as_ptr() as usize,
            current_mode: mode as *const () as usize,
            is_top_state: yes as *const () as usize,
            controller_handler: original,
            controller_update: update as *const () as usize,
            settings_instance: 456,
            in_game: 4,
            ..Layout::default()
        };
        let base = crate::layout::LAYOUT.get_or_init(|| image);
        let mut handler = original;
        let settings = base.settings_instance;
        let object = state.as_mut_ptr().cast::<c_void>();
        let pad = (&raw mut handler).cast::<c_void>();
        // Mirror the native action dispatcher's transition check. The Mac
        // preference reader returns a keyboard mode for every saved string.
        let blocked = || unsafe {
            read_usize(object, IN_GAME_SETTINGS_OFFSET) != 0
                && read_u8(read_ptr(object, IN_GAME_UI_OFFSET), UI_SCHEME_OFFSET) != SCHEME_KEYBOARD
        };
        // SAFETY: all mock objects cover their fields and outlive each call.
        unsafe {
            let root = states.as_mut_ptr().cast::<c_void>();
            write_usize(root, STATES_IN_GAME_OFFSET, object as usize);
            MANAGER.store(root as usize, Ordering::Release);
            write_usize(object, 0, base.in_game);
            write_usize(object, IN_GAME_SETTINGS_OFFSET, settings);
            write_usize(object, IN_GAME_UI_OFFSET, ui.as_mut_ptr() as usize);
            write_usize(object, IN_GAME_HANDLER_OFFSET, pad as usize);
            write_usize(object, IN_GAME_WORLD_OFFSET, 1);
            object.cast::<u8>().add(IN_GAME_READY_OFFSET).write(READY);
            ui[UI_READY_OFFSET] = READY;
            ui[UI_SCHEME_OFFSET] = SCHEME_GAMEPAD;
            assert!(blocked());
            // Reject a changed slot. The client replaces the handler on a
            // profile switch, and each replacement needs the same callback.
            let mut hud = Settings::default();
            hud.sync_hud(base, object, PROMPTS[0], yes, yes, build);
            assert_eq!(handler, original);
            table[2 + CONTROLLER_UPDATE_SLOT] = base.controller_update;
            // Exercise the installed callback on both scheduling paths. Jobs never overlap.
            let exercise = |h: *mut c_void| {
                let address = h as usize;
                let object_address = object as usize;
                let installed = read_usize(h, 0) as *const usize;
                let run: unsafe extern "C" fn(*mut c_void, *mut c_void, f32) =
                    mem::transmute(installed.add(CONTROLLER_UPDATE_SLOT).read());
                let invoke = move || {
                    let mut input = (object_address, 0usize);
                    run(address as *mut c_void, (&raw mut input).cast(), 1.0 / 60.0);
                    input.1
                };
                assert_eq!(invoke(), 1);
                assert_eq!(read_usize(object, IN_GAME_SETTINGS_OFFSET), settings);
                assert_eq!(std::thread::spawn(invoke).join().unwrap(), 1);
                assert_eq!(read_usize(object, IN_GAME_SETTINGS_OFFSET), settings);
            };
            for prompt in PROMPTS {
                hud.sync_hud(base, object, prompt, yes, yes, build);
                write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
                handler = original;
                hud.sync_hud(base, object, prompt, yes, yes, build);
                assert_ne!(handler, original);
                let installed = &*(handler as *const [usize; CONTROLLER_METHODS]);
                assert_eq!(installed[20], update_controller as *const () as usize);
                assert_eq!(installed[25], table[2 + 25]);
                assert_eq!(
                    (handler as *const usize).sub(2).cast::<[usize; 2]>().read(),
                    [17, 23]
                );
                write_f32(object, IN_GAME_DELAY_OFFSET, 0.);
                hud.sync_hud(base, object, prompt, yes, yes, build);
                assert_eq!(
                    object.byte_add(IN_GAME_DELAY_OFFSET).cast::<f32>().read(),
                    HUD_REBUILD_DELAY
                );
                exercise(pad);
            }
            // The same installed callback must accept either player's handler
            // on both scheduling paths, with no HUD rebuild even on a mode change.
            let mut second = original;
            let p2 = (&raw mut second).cast::<c_void>();
            write_usize(object, IN_GAME_PLAYERS_OFFSET, 2);
            assert!(coop_in_world(base));
            handler = original;
            hud.sync_hud(base, object, 0, yes, yes, build);
            assert_eq!(handler, original); // incomplete pair
            write_usize(
                object,
                IN_GAME_HANDLER_OFFSET + IN_GAME_HANDLER_STRIDE,
                p2 as usize,
            );
            write_f32(object, IN_GAME_DELAY_OFFSET, 0.);
            hud.sync_hud(base, object, 0, yes, yes, build);
            assert_eq!(read_usize(object, IN_GAME_PENDING_BUILD_OFFSET), 0);
            assert_eq!(
                object.byte_add(IN_GAME_DELAY_OFFSET).cast::<f32>().read(),
                HUD_REBUILD_DELAY
            );
            assert_ne!(handler, original);
            assert_eq!(second, handler);
            exercise(pad);
            exercise(p2);
            write_usize(object, IN_GAME_PLAYERS_OFFSET, 1);
            assert!(!coop_in_world(base));
            MANAGER.store(0, Ordering::Release);
            let passthrough = |mode, handler, top| {
                let mut calls = 0;
                controller_frame(base, object, handler, mode, top, || {
                    calls += 1;
                    assert!(blocked());
                });
                assert_eq!(calls, 1);
            };
            passthrough(CONTROLLER, p2, yes);
            passthrough(MOUSE, pad, yes);
            passthrough(WASD, pad, yes);
            passthrough(CONTROLLER, pad, overlay);
            passthrough(CONTROLLER, ptr::null_mut(), yes);
            write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 1);
            passthrough(CONTROLLER, pad, yes);
            write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
            controller_frame(base, object, pad, CONTROLLER, yes, || {
                write_usize(object, IN_GAME_SETTINGS_OFFSET, 42);
            });
            assert_eq!(read_usize(object, IN_GAME_SETTINGS_OFFSET), 42);
            passthrough(CONTROLLER, pad, yes);
            write_usize(object, IN_GAME_SETTINGS_OFFSET, settings);
            ui[UI_SCHEME_OFFSET] = SCHEME_KEYBOARD;
            controller_frame(base, object, pad, CONTROLLER, yes, || {
                assert_eq!(read_usize(object, IN_GAME_SETTINGS_OFFSET), settings);
            });
            ui[UI_SCHEME_OFFSET] = SCHEME_GAMEPAD;
            ui[UI_READY_OFFSET] = 0;
            passthrough(CONTROLLER, pad, yes);
        }
    }

    #[test]
    fn input_tab_tracks_families_and_player_assignments() {
        let mut now = [SlotFrame::default(); MAX_PADS];
        let frame = |id, family| {
            SlotFrame::new(
                id,
                crate::pad::PadState {
                    connected: true,
                    family,
                    ..Default::default()
                },
            )
        };
        now[0] = frame(1, 3);
        let solo = devices_signature(&now, Some(1), None);
        now[1] = frame(2, 3);
        let pair = devices_signature(&now, Some(1), None);
        assert_ne!(solo, pair);
        let coop = devices_signature(&now, Some(1), Some(2));
        assert_ne!(pair, coop);
        assert_ne!(coop, devices_signature(&now, Some(2), Some(1)));
        now[1] = frame(2, 0); // same prompt art, different Apple family
        assert_ne!(coop, devices_signature(&now, Some(1), Some(2)));
    }

    #[test]
    fn hud_switches_only_when_safe() {
        let mut settings = Settings::default();
        let mut state = [0u8; IN_GAME_PLAYERS_OFFSET + size_of::<usize>()];
        let mut ui = [0u8; UI_READY_OFFSET + 1];
        let table = [1usize; VTABLE_PREFIX + CONTROLLER_METHODS];
        let image = Layout {
            in_game: 1,
            keyboard_handler: 2,
            controller_handler: table[VTABLE_PREFIX..].as_ptr() as usize,
            ..Layout::default()
        };
        let mut handler = image.keyboard_handler;
        let object = state.as_mut_ptr().cast::<c_void>();
        // SAFETY: the mock buffers cover the checked client fields. All live
        // until the end of this test. No client function is called.
        unsafe {
            write_usize(object, 0, image.in_game);
            write_usize(object, IN_GAME_WORLD_OFFSET, 1);
            write_usize(object, IN_GAME_UI_OFFSET, ui.as_ptr() as usize);
            write_usize(object, IN_GAME_HANDLER_OFFSET, (&raw mut handler) as usize);
            state[IN_GAME_READY_OFFSET] = READY;
            ui[UI_READY_OFFSET] = READY;
            let pending = || read_usize(object, IN_GAME_PENDING_BUILD_OFFSET);
            settings.sync_hud(&image, object, 2, yes, overlay, build);
            assert_eq!(pending(), 0);
            settings.sync_hud(&image, object, 2, yes, yes, build);
            assert_eq!(pending(), 11);
            ui[UI_SCHEME_OFFSET] = SCHEME_GAMEPAD;
            handler = image.controller_handler;
            settings.sync_hud(&image, object, 0, yes, yes, build);
            assert_eq!(pending(), 11);
            write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
            write_f32(object, IN_GAME_DELAY_OFFSET, 0.);
            settings.sync_hud(&image, object, 4, overlay, yes, build);
            assert_eq!(pending(), 0);
            assert_eq!(
                ptr::read_unaligned(object.byte_add(IN_GAME_DELAY_OFFSET).cast::<f32>()),
                HUD_REBUILD_DELAY
            );
            settings.sync_hud(&image, object, 4, yes, yes, build);
            assert_eq!(pending(), 11);
            write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
            settings.sync_hud(&image, object, 0, yes, yes, build);
            assert_eq!(pending(), 10);
            assert_eq!(handler, image.controller_handler);
        }
    }
}
