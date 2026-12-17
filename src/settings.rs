use crate::patch::*;
use std::ffi::c_void;
use std::mem;
use std::ptr;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::OnceLock;

// Callback globals read by the vtable-installed `change` hook. `CHANGE_METHODS`
// lives in static memory for the process lifetime so `listener->methods` stays valid.
static CALLBACK_BASE: AtomicUsize = AtomicUsize::new(0);
static CHANGE_METHODS: OnceLock<[usize; METHOD_LISTENER_SLOTS]> = OnceLock::new();

// The client decides whether to switch, releases the pad and restores its last keyboard mode.
// SAFETY: call on the main thread of the verified image while its player manager is live.
pub(crate) unsafe fn return_to_keyboard(base: usize) {
    // SAFETY: borrow the current client only for this call. Check its table and slot first.
    unsafe {
        let client = read_ptr(base as *const c_void, CLIENT);
        let methods = base + CLIENT_METHODS;
        if has_type(base, client, CLIENT_METHODS)
            && read_usize(methods as *const c_void, KEYBOARD_METHOD_OFFSET)
                == base + RETURN_TO_KEYBOARD
        {
            let leave: unsafe extern "C" fn(*mut c_void) -> bool =
                mem::transmute(base + RETURN_TO_KEYBOARD);
            leave(client);
        }
    }
}

#[derive(Default)]
pub(crate) struct Settings {
    hud_device: u32,
    last_mode: i32,
    last_device: u32,
}

impl Settings {
    /// Synchronizes the in-game HUD scheme and the native Input settings tab
    /// with the current input mode and active controller device ID.
    ///
    /// # Safety
    ///
    /// `base` must be the verified Mach-O image load address of the supported
    /// arm64 Path of Exile 2 build, and this must run on the game's main thread
    /// while the client's state and input managers are initialized.
    pub(crate) unsafe fn sync(&mut self, base: usize, mode: i32, device: u32) {
        // SAFETY: `base + STATES` is the client's static state-manager pointer slot.
        let states = unsafe { read_ptr(base as *const c_void, STATES) };
        if !states.is_null() && (mode == CONTROLLER || mode == WASD || mode == MOUSE) {
            // SAFETY: Non-null `states` holds the current state pointer at `STATES_IN_GAME_OFFSET`;
            // the three function offsets are verified entry points on this build.
            unsafe {
                let state = read_ptr(states, STATES_IN_GAME_OFFSET);
                let wanted = if mode == CONTROLLER { device } else { 0 };
                let is_top: unsafe extern "C" fn(*mut c_void) -> bool =
                    mem::transmute(base.wrapping_add(IS_TOP_STATE) as *const ());
                let can_switch: unsafe extern "C" fn(*mut c_void) -> bool =
                    mem::transmute(base.wrapping_add(CAN_SWITCH_SCHEME) as *const ());
                let build_scheme: unsafe extern "C" fn(*mut c_void, i32) -> NativeResult =
                    mem::transmute(base.wrapping_add(BUILD_SCHEME) as *const ());
                self.sync_hud(base, state, wanted, is_top, can_switch, build_scheme);
            }
        }

        // Follow the manager's current subscription. A scene change destroys the tab.
        // SAFETY: `base + MANAGER + MANAGER_LISTENER_OFFSET` holds the active tab listener pointer.
        let listener = unsafe {
            read_ptr(
                base.wrapping_add(MANAGER) as *const c_void,
                MANAGER_LISTENER_OFFSET,
            )
        }
        .cast::<Listener>();
        // SAFETY: `has_type` checks non-null and exact `TAB_LISTENER` vtable before reading `owner`.
        if !unsafe { has_type(base, listener.cast::<c_void>(), TAB_LISTENER) } {
            self.last_mode = 0;
            return;
        }
        // SAFETY: Verified `TabListener` owns a valid `owner` pointer field.
        let tab = unsafe { ptr::read_unaligned(ptr::addr_of!((*listener).owner)) };
        // SAFETY: `has_type` checks non-null and exact `INPUT_TAB` vtable.
        if !unsafe { has_type(base, tab, INPUT_TAB) } {
            self.last_mode = 0;
            return;
        }

        // SAFETY: Verified `InputTab` holds its method picker pointer at `INPUT_TAB_PICKER_OFFSET`.
        let picker = unsafe { read_ptr(tab, INPUT_TAB_PICKER_OFFSET) };
        if !unsafe { has_type(base, picker, METHOD_PICKER) } {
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
            if !unsafe { add_controller(base, tab, picker) } {
                return;
            }
            self.last_mode = 0;
        } else if bytes != PICKER_THREE_ROW_BYTES {
            return;
        }

        if mode == self.last_mode && device == self.last_device {
            return;
        }
        self.last_mode = mode;
        self.last_device = device;

        // SAFETY: `SELECT_ROW`, `REFRESH_DEVICES`, and `REFRESH_INPUT` match the client's ABI;
        // no Rust references to game objects or `self` are reachable from reentrant `change`.
        unsafe {
            let select_row: unsafe extern "C" fn(*mut c_void, usize) -> bool =
                mem::transmute(base.wrapping_add(SELECT_ROW) as *const ());
            if device != 0 && mode == CONTROLLER {
                let refresh_devices: unsafe extern "C" fn(*mut c_void) =
                    mem::transmute(base.wrapping_add(REFRESH_DEVICES) as *const ());
                refresh_devices(tab);
                let _ = select_row(picker, CONTROLLER_ROW);
                controller_controls(base, tab);
            } else if mode == MOUSE || mode == WASD {
                let refresh_input: unsafe extern "C" fn(*mut c_void) =
                    mem::transmute(base.wrapping_add(REFRESH_INPUT) as *const ());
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
        base: usize,
        state: *mut c_void,
        wanted: u32,
        top: unsafe extern "C" fn(*mut c_void) -> bool,
        can_switch: unsafe extern "C" fn(*mut c_void) -> bool,
        build: unsafe extern "C" fn(*mut c_void, i32) -> NativeResult,
    ) {
        // SAFETY: the state is borrowed from the verified client between frames.
        if !unsafe { in_world(base, state) } {
            self.hud_device = 0;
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
            CONTROLLER_HANDLER
        } else {
            KEYBOARD_HANDLER
        };
        // SAFETY: Verified `InGameState` holds its active input handler at `IN_GAME_HANDLER_OFFSET`.
        let handler = unsafe { read_ptr(state, IN_GAME_HANDLER_OFFSET) };
        let hooked = gamepad
            && !handler.is_null()
            && CONTROLLER_JOB
                .get()
                .is_some_and(|job| unsafe { read_usize(handler, 0) == job.address_point() });
        if !hooked && !unsafe { has_type(base, handler, expected_handler) } {
            return;
        }

        if gamepad {
            // SAFETY: Refreshing the controller HUD timeout keeps it alive under overlays.
            unsafe { write_f32(state, IN_GAME_DELAY_OFFSET, HUD_REBUILD_DELAY) };
        }
        // SAFETY: Non-null pending build future means a scheme swap is already in flight.
        if !unsafe { read_ptr(state, IN_GAME_PENDING_BUILD_OFFSET) }.is_null() {
            return;
        }
        if !gamepad {
            self.hud_device = 0;
        }
        if gamepad && self.hud_device == 0 {
            self.hud_device = wanted;
        }
        if gamepad == (wanted != 0) && self.hud_device == wanted {
            if gamepad && !hooked {
                // SAFETY: the original handler and its settled HUD match the live device.
                unsafe { install_controller_update(base, handler) };
            }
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
        self.hud_device = wanted;
    }
}

// SAFETY: state comes from the verified state manager for this update.
unsafe fn in_world(base: usize, state: *mut c_void) -> bool {
    unsafe {
        has_type(base, state, IN_GAME)
            && read_u8(state, IN_GAME_READY_OFFSET) != 0
            && !read_ptr(state, IN_GAME_WORLD_OFFSET).is_null()
    }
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
    base: usize,
    main_thread: std::thread::ThreadId,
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
unsafe fn install_controller_update(base: usize, handler: *mut c_void) {
    let original = base + CONTROLLER_HANDLER;
    // SAFETY: the verified table has two ABI header words before the
    // address point and 40 methods after it. Copy both parts together.
    unsafe {
        let start = (original as *const usize).sub(VTABLE_PREFIX);
        let table = &*start.cast::<[usize; VTABLE_PREFIX + CONTROLLER_METHODS]>();
        let index = VTABLE_PREFIX + CONTROLLER_UPDATE_SLOT;
        if table[index] != base + CONTROLLER_UPDATE {
            return;
        }
        let job = CONTROLLER_JOB.get_or_init(|| {
            let mut table = *table;
            table[index] = update_controller as *const () as usize;
            ControllerJob {
                base,
                main_thread: std::thread::current().id(),
                table,
            }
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
    let Some(job) = CONTROLLER_JOB.get() else {
        return;
    };
    let base = job.base;
    // SAFETY: the native input job owns the handler and its enclosing
    // state for the call. Resolve the current state anew on every update.
    unsafe {
        let update: unsafe extern "C" fn(*mut c_void, *mut c_void, f32) =
            mem::transmute(base + CONTROLLER_UPDATE);
        if std::thread::current().id() != job.main_thread {
            return update(handler, input, dt);
        }
        let mode: unsafe extern "C" fn() -> i32 = mem::transmute(base + CURRENT_MODE);
        let top: unsafe extern "C" fn(*mut c_void) -> bool = mem::transmute(base + IS_TOP_STATE);
        let states = read_ptr(base as *const c_void, STATES);
        if states.is_null() {
            return update(handler, input, dt);
        }
        let state = read_ptr(states, STATES_IN_GAME_OFFSET);
        controller_frame(base, state, handler, mode(), top, || {
            update(handler, input, dt)
        });
    }
}

// The Mac preference reader can never return Controller. The native dispatcher
// treats that mismatch as a pending layout change and discards bound actions.
// Use its no-preference path only for the stable controller input job. Bindings
// are read through the handler's own settings pointer, which stays intact.
unsafe fn controller_frame(
    base: usize,
    state: *mut c_void,
    handler: *mut c_void,
    mode: i32,
    top: unsafe extern "C" fn(*mut c_void) -> bool,
    update: impl FnOnce(),
) {
    // SAFETY: only the main-thread input job borrows this state for the
    // call. The other known settings readers run outside it (docs/patches.md).
    // Keep no Rust reference across the native callback.
    unsafe {
        if mode != CONTROLLER
            || !in_world(base, state)
            || read_ptr(state, IN_GAME_HANDLER_OFFSET) != handler
            || !read_ptr(state, IN_GAME_PENDING_BUILD_OFFSET).is_null()
            || ready_scheme(state) != Some(SCHEME_GAMEPAD)
            || !top(state)
        {
            return update();
        }
        let settings = base + SETTINGS_INSTANCE;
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

unsafe fn has_type(base: usize, ptr: *const c_void, table: usize) -> bool {
    if ptr.is_null() {
        return false;
    }
    // SAFETY: Non-null C++ object carries its vtable pointer at offset 0.
    unsafe { read_usize(ptr, 0) == base.wrapping_add(table) }
}

unsafe fn chosen(base: usize, picker: *mut c_void) -> i32 {
    if picker.is_null() {
        return 0;
    }
    // SAFETY: `SELECTED` returns a pointer to the picker's selected `TaggedMode` or null.
    let entry = unsafe {
        let selected: unsafe extern "C" fn(*mut c_void) -> *const TaggedMode =
            mem::transmute(base.wrapping_add(SELECTED) as *const ());
        selected(picker)
    };
    if entry.is_null() {
        return 0;
    }
    // SAFETY: Non-null `entry` points to a valid `TaggedMode` owned by the picker.
    let kind = unsafe { ptr::read_unaligned(ptr::addr_of!((*entry).kind)) };
    if kind == base.wrapping_add(METHOD_TAG) {
        i32::from(unsafe { ptr::read_unaligned(ptr::addr_of!((*entry).value)) })
    } else {
        0
    }
}

unsafe extern "C" fn change(listener: *mut Listener) {
    if listener.is_null() {
        return;
    }
    let base = CALLBACK_BASE.load(Ordering::Acquire);
    // SAFETY: `listener` is a live `MethodListener` whose `owner` is the `InputTab`.
    let owner = unsafe { ptr::read_unaligned(ptr::addr_of!((*listener).owner)) };
    let picker = if owner.is_null() {
        ptr::null_mut()
    } else {
        // SAFETY: Non-null `owner` is the `InputTab` owning its picker at `INPUT_TAB_PICKER_OFFSET`.
        unsafe { read_ptr(owner, INPUT_TAB_PICKER_OFFSET) }
    };
    // SAFETY: `base` and `picker` come from the verified client instance.
    let selected = unsafe { chosen(base, picker) };
    // Saving "gamepad" would fall through to the Mac parser's mouse default.
    if selected == CONTROLLER {
        crate::choose_input(CONTROLLER);
    } else {
        // SAFETY: `CHANGE_METHOD` is the original slot-4 handler for `MethodListener`.
        unsafe {
            let change_method: unsafe extern "C" fn(*mut Listener) =
                mem::transmute(base.wrapping_add(CHANGE_METHOD) as *const ());
            change_method(listener);
        }
        if selected == MOUSE || selected == WASD {
            crate::choose_input(selected);
        }
    }
}

unsafe fn observe_choice(base: usize, tab: *mut c_void, picker: *mut c_void) -> bool {
    // SAFETY: `GET_SIGNAL` returns a 24-byte handle via arm64 x8; `RELEASE_SIGNAL` releases it.
    let (get_signal, release_signal) = unsafe {
        let get_signal: unsafe extern "C" fn(*mut c_void, i32) -> NativeResult =
            mem::transmute(base.wrapping_add(GET_SIGNAL) as *const ());
        let release_signal: unsafe extern "C" fn(*mut NativeResult) =
            mem::transmute(base.wrapping_add(RELEASE_SIGNAL) as *const ());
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
    // SAFETY: `has_type` verifies non-null `METHOD_LISTENER` before reading `owner`.
    let valid = unsafe { has_type(base, listener.cast::<c_void>(), METHOD_LISTENER) }
        && unsafe { ptr::read_unaligned(ptr::addr_of!((*listener).owner)) } == tab;
    if valid {
        CALLBACK_BASE.store(base, Ordering::Release);
        let table = CHANGE_METHODS.get_or_init(|| {
            let src = base.wrapping_add(METHOD_LISTENER) as *const [usize; METHOD_LISTENER_SLOTS];
            // SAFETY: Verified `METHOD_LISTENER` vtable has at least `METHOD_LISTENER_SLOTS` words.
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
    // SAFETY: `signal` was returned by `GET_SIGNAL` and must always be released.
    unsafe { release_signal(&raw mut signal) };
    valid
}

unsafe fn add_controller(base: usize, tab: *mut c_void, picker: *mut c_void) -> bool {
    // SAFETY: `ITEM` returns a pointer to the requested `TaggedMode` entry.
    let item: unsafe extern "C" fn(*mut c_void, usize) -> *const TaggedMode =
        unsafe { mem::transmute(base.wrapping_add(ITEM) as *const ()) };
    let first = unsafe { item(picker, MOUSE_ROW) };
    let second = unsafe { item(picker, WASD_ROW) };
    // SAFETY: `has_type` checks non-null and exact `METHOD_TAG` before reading `value`.
    let valid = unsafe {
        has_type(base, first.cast::<c_void>(), METHOD_TAG)
            && has_type(base, second.cast::<c_void>(), METHOD_TAG)
            && i32::from(ptr::read_unaligned(ptr::addr_of!((*first).value))) == MOUSE
            && i32::from(ptr::read_unaligned(ptr::addr_of!((*second).value))) == WASD
            && observe_choice(base, tab, picker)
    };
    if !valid {
        return false;
    }

    // SAFETY: Verified client entry points for localization, row insertion, and string free.
    let (localize, add_method, release_label) = unsafe {
        let localize: unsafe extern "C" fn(u32) -> NativeResult =
            mem::transmute(base.wrapping_add(LOCALIZE) as *const ());
        let add_method: unsafe extern "C" fn(
            *mut c_void,
            *mut NativeResult,
            *mut TaggedMode,
            bool,
            i32,
        ) -> usize = mem::transmute(base.wrapping_add(ADD_METHOD) as *const ());
        let release_label: unsafe extern "C" fn(*mut c_void) =
            mem::transmute(base.wrapping_add(RELEASE_LABEL) as *const ());
        (localize, add_method, release_label)
    };

    // SAFETY: `base + CONTROLLER_LABEL` holds the `u32` localization key for the Controller row.
    let label_id =
        unsafe { ptr::read_unaligned(base.wrapping_add(CONTROLLER_LABEL) as *const u32) };
    let mut title = unsafe { localize(label_id) };
    let mut value = TaggedMode {
        kind: base.wrapping_add(METHOD_TAG),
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

    // SAFETY: Verified client entry points and static 2-word icon path at `base + CONTROLLER_ICON`.
    unsafe {
        let load_image: unsafe extern "C" fn(usize, usize, i32) -> NativeResult =
            mem::transmute(base.wrapping_add(LOAD_IMAGE) as *const ());
        let set_image: unsafe extern "C" fn(*mut c_void, usize, *mut NativeResult) =
            mem::transmute(base.wrapping_add(SET_IMAGE) as *const ());
        let release_image: unsafe extern "C" fn(*mut c_void) =
            mem::transmute(base.wrapping_add(RELEASE_IMAGE) as *const ());

        let icon_path = base.wrapping_add(CONTROLLER_ICON) as *const c_void;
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
unsafe fn controller_controls(base: usize, tab: *mut c_void) {
    // SAFETY: Verified client entry points for toggling controls and keyboard binding rows.
    let (show, hide_row) = unsafe {
        let show: unsafe extern "C" fn(*mut c_void, bool) =
            mem::transmute(base.wrapping_add(SHOW_CONTROL) as *const ());
        let hide_row: unsafe extern "C" fn(*mut c_void, usize) =
            mem::transmute(base.wrapping_add(HIDE_KEYBOARD_ROW) as *const ());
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
        let base = original - CONTROLLER_HANDLER;
        let mut handler = original;
        let settings = base + SETTINGS_INSTANCE;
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
            write_usize(object, 0, base + IN_GAME);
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
            hud.sync_hud(base, object, DEVICES[0], yes, yes, build);
            assert_eq!(handler, original);
            table[2 + CONTROLLER_UPDATE_SLOT] = base + CONTROLLER_UPDATE;
            for device in DEVICES {
                hud.sync_hud(base, object, device, yes, yes, build);
                write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
                handler = original;
                hud.sync_hud(base, object, device, yes, yes, build);
                assert_ne!(handler, original);
                let installed = &*(handler as *const [usize; CONTROLLER_METHODS]);
                assert_eq!(installed[20], update_controller as *const () as usize);
                assert_eq!(installed[25], table[2 + 25]);
                assert_eq!(
                    (handler as *const usize).sub(2).cast::<[usize; 2]>().read(),
                    [17, 23]
                );
                write_f32(object, IN_GAME_DELAY_OFFSET, 0.);
                hud.sync_hud(base, object, device, yes, yes, build);
                assert_eq!(
                    object.byte_add(IN_GAME_DELAY_OFFSET).cast::<f32>().read(),
                    HUD_REBUILD_DELAY
                );
                controller_frame(base, object, pad, CONTROLLER, yes, || assert!(!blocked()));
                assert_eq!(read_usize(object, IN_GAME_SETTINGS_OFFSET), settings);
            }
            let passthrough = |mode, handler, top| {
                let mut calls = 0;
                controller_frame(base, object, handler, mode, top, || {
                    calls += 1;
                    assert!(blocked());
                });
                assert_eq!(calls, 1);
            };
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
    fn hud_switches_only_when_safe() {
        let mut settings = Settings::default();
        let mut state = [0u8; IN_GAME_DELAY_OFFSET + size_of::<f32>()];
        let mut ui = [0u8; UI_READY_OFFSET + 1];
        let mut handler = KEYBOARD_HANDLER;
        let object = state.as_mut_ptr().cast::<c_void>();
        // SAFETY: the mock buffers cover the checked client fields. All live
        // until the end of this test. No client function is called.
        unsafe {
            write_usize(object, 0, IN_GAME);
            write_usize(object, IN_GAME_WORLD_OFFSET, 1);
            write_usize(object, IN_GAME_UI_OFFSET, ui.as_ptr() as usize);
            write_usize(object, IN_GAME_HANDLER_OFFSET, (&raw mut handler) as usize);
            state[IN_GAME_READY_OFFSET] = READY;
            ui[UI_READY_OFFSET] = READY;
            let pending = || read_usize(object, IN_GAME_PENDING_BUILD_OFFSET);
            settings.sync_hud(0, object, 2, yes, overlay, build);
            assert_eq!(pending(), 0);
            settings.sync_hud(0, object, 2, yes, yes, build);
            assert_eq!(pending(), 11);
            ui[UI_SCHEME_OFFSET] = SCHEME_GAMEPAD;
            handler = CONTROLLER_HANDLER;
            settings.sync_hud(0, object, 0, yes, yes, build);
            assert_eq!(pending(), 11);
            write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
            write_f32(object, IN_GAME_DELAY_OFFSET, 0.);
            settings.sync_hud(0, object, 4, overlay, yes, build);
            assert_eq!(pending(), 0);
            assert_eq!(
                ptr::read_unaligned(object.byte_add(IN_GAME_DELAY_OFFSET).cast::<f32>()),
                HUD_REBUILD_DELAY
            );
            settings.sync_hud(0, object, 4, yes, yes, build);
            assert_eq!(pending(), 11);
            write_usize(object, IN_GAME_PENDING_BUILD_OFFSET, 0);
            settings.sync_hud(0, object, 0, yes, yes, build);
            assert_eq!(pending(), 10);
            assert_eq!(handler, CONTROLLER_HANDLER);
        }
    }
}
