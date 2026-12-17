use std::{ffi::c_void, mem};

// The only supported native Mac client build (arm64). See docs/patches.md before editing.
// tools/identity.rs exports just the values used by the Apple adapters.
pub const POE_NAME: &str = "Path of Exile 2";
pub const POE_BUNDLE: &str = "com.GGG.PathOfExile2";
pub const POE_TEAM: &str = "TJ6HQ3CPF2";
pub const POE_BUILD: &str = "334252";
pub const POE_UUID: &str = "1137CC34-9D9D-3173-BFE3-9B71D0752B4C";
pub const POE_SHA256: &str = "da7bc85969849be8c0fbae30161f55b7a0fa3d23a2eaa56d40780949ce493738";
pub const POE_BRIDGE: &str = "ApplicationBridge";
pub const POE_TICK: &str = "updateClient";
pub const POE_ENCODING: &str = "v16@0:8";
pub const UPDATE_CLIENT: usize = 0x3230e14;

// Addresses relative to the Mach-O executable header unless marked as fields.
pub const MANAGER_READY: usize = 0x61c8418;
pub const MANAGER: usize = 0x61c8420;
pub const DEVICE_OFFSET: usize = 0x108; // manager field
pub const EMPTY_METHODS: usize = 0x4d47970;
pub const ALLOCATE: usize = 0x331be78;
pub const PLAYERS_READY: usize = 0x4edcb60;
pub const PLAYERS: usize = 0x4edcb80;
pub const ASSIGNED: usize = 0x209798c;
pub const ASSIGN: usize = 0x20975c8;
pub const CURRENT_MODE: usize = 0x27c6158;
pub const SET_MODE: usize = 0x27c607c;
pub const SETTINGS: usize = 0x2067108;
pub(crate) const SETTINGS_INSTANCE: usize = 0x4edc418;
pub const AUTO_SWITCH: usize = 0x207b4ec;

// The native keyboard transition checks the current state and auto-detection setting.
pub(crate) const CLIENT: usize = 0x61cce40;
pub(crate) const CLIENT_METHODS: usize = 0x4972a08;
pub(crate) const KEYBOARD_METHOD_OFFSET: usize = 0x58;
pub(crate) const RETURN_TO_KEYBOARD: usize = 0x814840;

// Native haptics. The play listener identifies the owner without adding a listener.
pub(crate) const PLAY_HAPTIC_OFFSET: usize = 0x180;
pub(crate) const HAPTIC_METHODS: usize = 0x4975a38;
pub(crate) const PLAY_HAPTIC: usize = 0x81adec;
pub(crate) const HAPTIC_OWNER_METHODS: usize = 0x4972ac0;
pub(crate) const HAPTIC_BACKEND_OFFSET: usize = 0x630;
pub(crate) const RESOURCES: usize = 0x28ef49c;
pub(crate) const HAPTIC_TABLE: usize = 0x867008;
pub(crate) const HAPTIC_PATH: usize = 0x3ed9f00;
pub(crate) const HAPTIC_PATH_LEN: usize = 29;
pub(crate) const HAPTIC_LOADERS: [usize; 2] = [0x867000, 0x867004];
pub(crate) const FIND_HAPTIC: usize = 0x2ab6854;
// Three mandatory row references indexed directly by the client's health code.
// All other events are supplied by the game through the same callbacks.
pub(crate) const HEALTH_ROWS: [&str; 3] = [
    "HapticsCombatLifeHeartbeat",
    "HapticsCombatHitMedium",
    "HapticsCombatHitBig",
];
pub(crate) const HAPTIC_FOLDER: &str = "Audio/Haptics/";
pub(crate) const MAX_HAPTIC_BYTES: usize = 4 * 1024 * 1024;
pub(crate) const FILE_SYSTEM: usize = 0x3243a60;
pub(crate) const FILE_KEY: usize = 0x323f518;
pub(crate) const READ_FILE: usize = 0x3248548;
pub(crate) const FREE_ASSET_BYTES: usize = 0x331c32c;

#[repr(C)]
pub(crate) struct HapticSignal {
    pub dispatch: usize,
    pub first: *const HapticListener,
    pub inline: HapticListener,
}

#[repr(C)]
pub(crate) struct HapticListener {
    pub methods: usize,
    pub owner: usize,
    pub callback: usize,
    pub adjustment: usize,
}

#[repr(C, packed)]
pub(crate) struct HapticRow {
    pub id: *const u32,
    pub path: *const u32,
    pub priority: u32,
    pub gain: f32,
    pub looping: u8,
    pub category: u32,
    pub extra: [u8; 12],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct Effect {
    pub row: *const HapticRow,
    pub resource: usize,
}

#[repr(C)]
pub(crate) struct HapticParams {
    pub intensity: f32,
    pub pan: f32,
    pub reserved: u64,
}

#[repr(C)]
pub(crate) struct OutputMethods {
    pub destroy: extern "C" fn(usize),
    pub delete: extern "C" fn(usize),
    pub unused: [usize; 2],
    pub play: unsafe extern "C" fn(usize, *const Effect, *const HapticParams),
    pub update: unsafe extern "C" fn(usize, *const Effect, f32, f32),
    pub stop: unsafe extern "C" fn(usize, *const Effect),
    pub reset: extern "C" fn(usize, u32),
}

#[repr(C)]
pub(crate) struct OutputDevice {
    pub methods: &'static OutputMethods,
    pub gain: f32,
}

// The game frees the outer allocation after destroying its outputs and
// releasing the three resources. Our device lives in the same allocation.
#[repr(C)]
pub(crate) struct HapticBackend {
    pub health: [Effect; 3],
    pub outputs: [*const OutputDevice; 2],
    pub device: OutputDevice,
}

#[repr(C)]
pub(crate) struct Asset {
    pub ok: u8,
    pub begin: *mut u8,
    pub end: *mut u8,
    pub cap: *mut u8,
    pub message: [mem::MaybeUninit<usize>; 3],
}
const _: () = {
    use mem::{offset_of, size_of};
    assert!(size_of::<HapticRow>() == 41 && offset_of!(HapticRow, category) == 25);
    assert!(offset_of!(HapticBackend, outputs) == 48 && offset_of!(HapticBackend, device) == 64);
    assert!(offset_of!(OutputMethods, play) == 32 && offset_of!(OutputMethods, reset) == 56);
    assert!(size_of::<Asset>() == 56 && offset_of!(Asset, message) == 32);
};

pub const MOUSE: i32 = 1;
pub const CONTROLLER: i32 = 2;
pub const WASD: i32 = 4;
pub const PLAYER: usize = 0;
pub const PRESENT: u64 = 1 << 32;
pub const ACTIVATION: f32 = 0.9;

// Active device and prompt art by Apple profile (generic, DS4, DualSense, Xbox).
pub const DEVICES: [u32; 4] = [1, 2, 3, 4];
pub const PROMPTS: [u32; 4] = [1, 2, 5, 1];
// Each client bit in ascending order names a mask of Apple buttons.
// D-pad, Menu, View (also touchpad), L3/R3, bumpers, A/B/X/Y, triggers.
pub const BUTTONS: [u32; 16] = [
    1 << 4,
    1 << 5,
    1 << 6,
    1 << 7,
    1 << 12,
    (1 << 13) | (1 << 14),
    1 << 10,
    1 << 11,
    1 << 8,
    1 << 9,
    1,
    1 << 1,
    1 << 2,
    1 << 3,
    1 << 15,
    1 << 16,
];

pub const PROVIDER_STUBS: [usize; 14] = [
    0x36e30c8, 0x36e30cc, 0x36e30e0, 0x36e30e8, 0x36e30ec, 0x36e30f0, 0x36e30f4, 0x36e30f8,
    0x36e30fc, 0x36e3100, 0x36e310c, 0x36e3114, 0x36e311c, 0x36e3128,
];
pub const LIST_SLOT: usize = 9;
pub const CONNECTED_SLOT: usize = 10;
pub const ART_SLOT: usize = 11;
pub const SAMPLE_SLOT: usize = 12;

// Apple arm64 C ABI. Large aggregates return indirectly in x8.
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub(crate) struct Sample {
    pub buttons: u32,
    pub lx: f32,
    pub ly: f32,
    pub rx: f32,
    pub ry: f32,
    pub lt: f32,
    pub rt: f32,
    pub valid: u8,
}
#[repr(C)]
#[derive(Default)]
pub(crate) struct DeviceList {
    pub begin: *mut u32,
    pub end: *mut u32,
    pub cap: *mut u32,
}
const _: () = {
    use std::mem::{offset_of, size_of};
    assert!(size_of::<Sample>() == 32 && offset_of!(Sample, valid) == 28);
    assert!(offset_of!(Sample, lx) == 4 && offset_of!(Sample, rx) == 12);
    assert!(size_of::<DeviceList>() == 24);
};

// InGameState owns an independent HUD and input handler for each UI scheme.
pub(crate) const STATES: usize = 0x61cfe40;
pub(crate) const IN_GAME: usize = 0x4c00048;
pub(crate) const KEYBOARD_HANDLER: usize = 0x49730b8;
pub(crate) const CONTROLLER_HANDLER: usize = 0x4972f68;
pub(crate) const VTABLE_PREFIX: usize = 2; // offset to top and RTTI pointer
pub(crate) const CONTROLLER_METHODS: usize = 40;
pub(crate) const CONTROLLER_UPDATE_SLOT: usize = 20;
pub(crate) const CONTROLLER_UPDATE: usize = 0x83d338;
pub(crate) const IS_TOP_STATE: usize = 0x1f0cff8;
pub(crate) const CAN_SWITCH_SCHEME: usize = 0x1945438;
pub(crate) const BUILD_SCHEME: usize = 0x193e4c4;

// Native Input tab on the same build. Source and lookup steps are in the sibling workbench.
pub(crate) const TAB_LISTENER: usize = 0x4b1ac58;
pub(crate) const INPUT_TAB: usize = 0x4b14428;
pub(crate) const METHOD_PICKER: usize = 0x4d58108;
pub(crate) const METHOD_TAG: usize = 0x12c0df8;
pub(crate) const METHOD_LISTENER: usize = 0x4b1a9c8;
pub(crate) const CHANGE_METHOD: usize = 0x12c0f54;
pub(crate) const GET_SIGNAL: usize = 0x8da0b8;
pub(crate) const RELEASE_SIGNAL: usize = 0x4ab60;
pub(crate) const CONTROLLER_LABEL: usize = 0x3fc0be8;
pub(crate) const CONTROLLER_ICON: usize = 0x4a92010;
pub(crate) const LOCALIZE: usize = 0x2a1b468;
pub(crate) const RELEASE_LABEL: usize = 0x331c2f0;
pub(crate) const LOAD_IMAGE: usize = 0x39fe150;
pub(crate) const RELEASE_IMAGE: usize = 0x28eeef8;
pub(crate) const ADD_METHOD: usize = 0x398538c;
pub(crate) const SET_IMAGE: usize = 0x3985f00;
pub(crate) const ITEM: usize = 0x3985a20;
pub(crate) const SELECTED: usize = 0x398626c;
pub(crate) const SELECT_ROW: usize = 0x39867b8;
pub(crate) const REFRESH_DEVICES: usize = 0x127ce24;
pub(crate) const REFRESH_INPUT: usize = 0x12801a0;
pub(crate) const SHOW_CONTROL: usize = 0x394cccc;
pub(crate) const HIDE_KEYBOARD_ROW: usize = 0x1262b1c;

// Nontrivial return values, tagged option entries and listener vtable layout.
pub(crate) const TAGGED_MODE_PAD: usize = 23;
pub(crate) const RESULT_WORDS: usize = 3;
pub(crate) const RESULT_PRIMARY_WORD: usize = 0;
pub(crate) const IMAGE_CONTROL_WORD: usize = 1;
pub(crate) const LABEL_TAG_OFFSET: usize = 23;
pub(crate) const METHOD_LISTENER_SLOTS: usize = 5;
pub(crate) const METHOD_LISTENER_CHANGE_SLOT: usize = 4;

// Picker row indices and item vector byte lengths (16 bytes per row).
pub(crate) const MOUSE_ROW: usize = 0;
pub(crate) const WASD_ROW: usize = 1;
pub(crate) const CONTROLLER_ROW: usize = 2;
pub(crate) const PICKER_TWO_ROW_BYTES: usize = 32;
pub(crate) const PICKER_THREE_ROW_BYTES: usize = 48;
pub(crate) const PICKER_SIGNAL_INDEX: i32 = 0;

// InGameState and HUD layout field offsets.
pub(crate) const STATES_IN_GAME_OFFSET: usize = 0xc8;
pub(crate) const IN_GAME_UI_OFFSET: usize = 0x2e8;
pub(crate) const IN_GAME_HANDLER_OFFSET: usize = 0x2f0;
pub(crate) const IN_GAME_WORLD_OFFSET: usize = 0x310;
pub(crate) const IN_GAME_READY_OFFSET: usize = 0x318;
pub(crate) const IN_GAME_SETTINGS_OFFSET: usize = 0x4b0;
pub(crate) const IN_GAME_PENDING_BUILD_OFFSET: usize = 0x4b8;
pub(crate) const IN_GAME_DELAY_OFFSET: usize = 0x4f8;
pub(crate) const UI_SCHEME_OFFSET: usize = 0x5b0;
pub(crate) const UI_READY_OFFSET: usize = 0x5b1;
pub(crate) const HUD_REBUILD_DELAY: f32 = 4.0;

// Input tab, picker and manager field offsets.
pub(crate) const MANAGER_LISTENER_OFFSET: usize = 0x90;
pub(crate) const INPUT_TAB_PICKER_OFFSET: usize = 0x290;
pub(crate) const PICKER_SIGNAL_OFFSET: usize = 0x348;
pub(crate) const SIGNAL_LISTENER_OFFSET: usize = 0x8;
pub(crate) const PICKER_ITEMS_BEGIN_OFFSET: usize = 0x5a0;
pub(crate) const PICKER_ITEMS_END_OFFSET: usize = 0x5a8;
pub(crate) const TAB_CONTROLLER_CONTROLS_BEGIN: usize = 0x338;
pub(crate) const TAB_CONTROLLER_CONTROLS_END: usize = 0x340;
pub(crate) const TAB_MAX_CONTROLLER_CONTROLS: usize = 128;
pub(crate) const TAB_HIDE_CONTROLS: [usize; 2] = [0x310, 0x2a0];
pub(crate) const TAB_SHOW_CONTROLS: [usize; 2] = [0x318, 0x330];
pub(crate) const TAB_KEYBOARD_ROW_OWNER: usize = 0x2d0;
pub(crate) const TAB_KEYBOARD_ROWS: [usize; 4] = [0x2a8, 0x2c0, 0x2e0, 0x2f8];
pub(crate) const TAB_KEYBOARD_ROW_FLAG_DELTA: usize = 0x8;

// The client owns its picker, localization, textures, and controls. Nontrivial
// return values use arm64's x8 indirect result buffer, including shared handles.
#[repr(C)]
pub(crate) struct TaggedMode {
    pub kind: usize,
    pub value: u8,
    pub space: [u8; TAGGED_MODE_PAD],
}

#[repr(C)]
pub(crate) struct NativeResult {
    // Some native handles leave unused words or inline string bytes uninitialized.
    pub words: [mem::MaybeUninit<usize>; RESULT_WORDS],
}

#[repr(C)]
pub(crate) struct Listener {
    pub methods: usize,
    pub owner: *mut c_void,
}

const _: () = assert!(mem::size_of::<TaggedMode>() == 32);
const _: () = assert!(mem::size_of::<NativeResult>() == 24);
const _: () = assert!(mem::size_of::<Listener>() == 16);
const _: () = assert!(LABEL_TAG_OFFSET < mem::size_of::<NativeResult>());
const _: () = assert!(METHOD_LISTENER_CHANGE_SLOT < METHOD_LISTENER_SLOTS);
const _: () = assert!(RESULT_PRIMARY_WORD < RESULT_WORDS);
const _: () = assert!(IMAGE_CONTROL_WORD < RESULT_WORDS);

// Scheme constants and method arguments for this particular client.
pub(crate) const SCHEME_KEYBOARD: u8 = 0;
pub(crate) const SCHEME_GAMEPAD: u8 = 1;
pub(crate) const ADD_ENABLED: bool = true;
pub(crate) const ADD_FLAGS: i32 = 0;
pub(crate) const IMAGE_FLAGS: i32 = 0;
pub(crate) const READY: u8 = 1;
