//! Resolve only the native interfaces used by the add-on, once before the first frame.
use crate::{image::Image, patch::*};
use std::sync::OnceLock;

pub(crate) const FRAME_TARGET: u64 = 0x40843fbcdbe1c493;
pub(crate) static LAYOUT: OnceLock<Layout> = OnceLock::new();

#[derive(Debug)]
#[cfg_attr(test, derive(Default))]
pub(crate) struct Layout {
    pub manager_ready: usize,
    pub manager: usize,
    pub empty_methods: usize,
    pub allocate: usize,
    pub players_ready: usize,
    pub players: usize,
    pub assigned: usize,
    pub assign: usize,
    pub current_mode: usize,
    pub set_mode: usize,
    pub settings: usize,
    pub settings_instance: usize,
    pub auto_switch: usize,
    pub client: usize,
    pub client_methods: usize,
    pub return_to_keyboard: usize,
    pub haptics: Option<Haptics>,
    pub states: usize,
    pub in_game: usize,
    pub keyboard_handler: usize,
    pub controller_handler: usize,
    pub controller_update: usize,
    pub is_top_state: usize,
    pub can_switch_scheme: usize,
    pub build_scheme: usize,
    pub tab_listener: usize,
    pub input_tab: usize,
    pub method_picker: usize,
    pub method_tag: usize,
    pub method_listener: usize,
    pub change_method: usize,
    pub get_signal: usize,
    pub release_signal: usize,
    pub controller_label: usize,
    pub controller_icon: usize,
    pub localize: usize,
    pub release_label: usize,
    pub load_image: usize,
    pub release_image: usize,
    pub add_method: usize,
    pub set_image: usize,
    pub item: usize,
    pub selected: usize,
    pub select_row: usize,
    pub refresh_devices: usize,
    pub refresh_input: usize,
    pub show_control: usize,
    pub hide_keyboard_row: usize,
    pub provider_stubs: [usize; PROVIDER_SLOTS],
}

impl Layout {
    pub fn resolve(i: &Image) -> Option<Self> {
        // Follow the controller entry and return paths to the shared managers.
        // A call-site offset is used only after matching its enclosing function.
        let enter = i.find(0x7b67f2838aa1edd4)?;
        let leave = i.find(0x3aa7b9fe71ed735)?;
        let method = |pc, sig| i.check(i.branch(pc)?, sig);
        let singleton = 0x5c0a261586954f6d;
        let settings = method(enter + 0x40, 0x1fc39129069af6d)?;
        let players = method(enter + 0x50, 0x76118fd8e34694ce)?;
        let manager = method(enter + 0x58, singleton)?;
        let constructor = method(manager + 0x4c, 0x8be98a34cefc35a5)?;
        let allowed = method(enter + 0x8c, 0x1cc9fc13813d10d8)?;
        let assign = method(leave + 0x90, 0xc7b274a2601eafed)?;
        method(assign + 4, 0x607932d032c74b68)?;
        method(enter + 0xbc, 0x261efb293e24bc70)?;
        let client_methods = i.table(i.find(0xf91cd1a0d9798b2a)? + 0x44, 12)?;
        if i.slot(client_methods + KEYBOARD_METHOD_OFFSET)? != leave
            || i.branch(leave + 0x50)? != settings
            || i.branch(leave + 0x84)? != players
        {
            return None;
        }

        // A real provider must never be overwritten. Validate all 14 empty
        // implementations and check their addresses again at installation.
        let empty_methods = i.table(constructor + 0x90, PROVIDER_SLOTS + 1)?;
        let ret = 0xa617cf82a9ee51f;
        let no = 0x652fb5b1b36c10ad;
        let mut provider_stubs = [0; PROVIDER_SLOTS];
        for (slot, sig) in [
            0xaf63bd60ea01b7df,
            0xb9015ef0e48787c0,
            no,
            ret,
            ret,
            ret,
            ret,
            ret,
            ret,
            0x382296dfcfc626f9,
            no,
            0x652e45d0336c10ad,
            0xbc6228850c7b0af9,
            no,
        ]
        .into_iter()
        .enumerate()
        {
            provider_stubs[slot] = i.check(i.slot(empty_methods + 8 * slot)?, sig)?;
        }
        if i.slot(empty_methods + 8 * PROVIDER_SLOTS)? != 0 {
            return None;
        }
        // Verify ControllerManager signal forwarding (+0x08 / +0x88, record vtable
        // size +0x10 and notify +0x20) and slot 13 lightbar dispatch ABI.
        i.find(0x460fe7059207cd7d)?;
        i.find(0x0043ab6be64636f4)?;
        i.find(0xcfe9556949390b0e)?;

        // The controller update gained one argument setup inside a helper call,
        // then camera targeting. All three share one external calling convention.
        let controller_handler =
            i.table(i.find(0x7d2eac047399e8a6)? + 0x14, CONTROLLER_METHODS + 1)?;
        let controller_update = i.slot(controller_handler + 8 * CONTROLLER_UPDATE_SLOT)?;
        i.check(controller_update, 0xd32f9d9af5cee0c7)
            .or_else(|| i.check(controller_update, 0x388f59a53122210f))
            .or_else(|| i.check(controller_update, 0x745acc90bd081da9))?; // build 334949
        if i.slot(controller_handler.checked_sub(8 * VTABLE_PREFIX)?)? != 0
            || i.slot(controller_handler + 8 * CONTROLLER_METHODS)? != 0
        {
            return None;
        }
        i.find(0x896e7e75fbc90e04)?; // player input job
        let dispatch = i
            .find(0xafa5747d37a52d0d)
            .or_else(|| i.find(0xa1e2724caa11ed0d))?; // build 334949
        method(dispatch + 0x190, 0x9c91b93b36437bb1)?; // layout transition check

        let tab = i.find(0xf37391051ca6b8b0)?;
        let method_picker = i.table(i.find(0x8bd84a931305ed22)? + 0x2c, 0x570 / 8 + 1)?;
        let method_listener = i.table(tab + 0xac0, METHOD_LISTENER_SLOTS)?;
        let controller_label = i.reference(tab + 0x834)?.checked_add(8)?;
        i.constant(controller_label, 4)?;
        let controller_icon = i.table(tab + 0x850, 6)? + 32;
        let path = i.slot(controller_icon)?;
        i.wide_string(path, "Art/2DArt/UIImages/Common/GamepadIcon")?;
        if i.slot(controller_icon + 8)? != 37 {
            return None;
        }
        let get_signal = i.branch(tab + 0x9ac)?;
        i.check(get_signal, 0xf60a880eb12f9eef)
            .or_else(|| i.check(get_signal, 0x1e8e317c83302eef))
            .or_else(|| i.check(get_signal, 0xa23f86fca4660eef))?; // build 334949

        // Build 334949 only moved virtual slots here and grew an unrelated object.
        let in_game = i
            .find(0xc80e8408f3566533)
            .or_else(|| i.find(0x5c9da639519dd633))?;
        let can_switch_scheme = i
            .find(0xbad8bd17f7c7e3df)
            .or_else(|| i.find(0x4f8d6469d47187df))?;

        let free = 0xbb625c4ad52deb7d;
        Some(Self {
            manager_ready: i.global(manager + 0xc, 1)?,
            manager: i.global(manager + 0x1c, DEVICE_OFFSET + 8)?,
            empty_methods,
            provider_stubs,
            allocate: method(allowed + 0x14, 0x7ea8f408924b276)?,
            players_ready: i.global(players + 0xc, 1)?,
            players: i.global(players + 0x1c, 0x288)?,
            assigned: method(enter + 0x9c, 0x8af1382d9a00870e)?,
            assign,
            current_mode: method(enter + 0x68, 0xdebfbe8c0dab6f95)?,
            set_mode: method(enter + 0x164, 0x67a9843141ccb66c)?,
            settings,
            settings_instance: i.global(settings + 0x1c, 8)?,
            auto_switch: method(enter + 0x48, 0x371138b0a4f7f963)?,
            client: i.global(i.find(0x334dff19daeb4f48)? + 0x10, 8)?,
            client_methods,
            return_to_keyboard: leave,
            states: i.global(i.find(0xa7be201afa439151)? + 0x14, 8)?,
            in_game: i.table(in_game + 0x2c, 1)?,
            keyboard_handler: i.table(i.find(0xaea070c3a3e04502)? + 0x14, 1)?,
            controller_handler,
            controller_update,
            is_top_state: method(dispatch + 0x184, 0x62df603175c40521)?,
            can_switch_scheme,
            build_scheme: i.find(0xd629cc8f24d3c930)?,
            tab_listener: i.table(tab + 0x25d4, 5)?,
            input_tab: i.table(tab + 0x50, 1)?,
            method_picker,
            method_listener,
            method_tag: i.check(i.reference(tab + 0x83c)?, 0x5464ad22f8f093d)?,
            change_method: i.check(
                i.slot(method_listener + 8 * METHOD_LISTENER_CHANGE_SLOT)?,
                0xde2deef8945fe20,
            )?,
            get_signal,
            release_signal: method(tab + 0x2ca8, 0xa5c2d31a6178c7d5)?,
            controller_label,
            controller_icon,
            localize: method(tab + 0x884, 0x9d5886c051491b95)?,
            release_label: method(tab + 0x8e0, free)?,
            load_image: method(tab + 0x8fc, 0xb606c7f2ffff7b45)?,
            release_image: method(tab + 0x91c, 0x1b513efd272afd22)?,
            add_method: i.check(i.slot(method_picker + 0x570)?, 0x10965e127bddd4e8)?,
            set_image: method(tab + 0x90c, 0x90c8f9ee147dc921)?,
            item: i.find(0xf3e9e00f8f8a3967)?,
            selected: i.find(0x1c03d2e2634abccd)?,
            select_row: i.find(0x2ff08f437d8dce56)?,
            refresh_devices: method(tab + 0xb0c, 0xfd9825eb296d040c)?,
            refresh_input: method(tab + 0x2160, 0xbb7411c94ca428d9)?,
            show_control: i.find(0x95e290857c127809)?,
            hide_keyboard_row: i.find(0x71e5bc551087afc)?,
            haptics: Haptics::resolve(i),
        })
    }
}

#[derive(Debug)]
#[cfg_attr(test, derive(Default))]
pub(crate) struct Haptics {
    pub haptic_methods: usize,
    pub play_haptic: usize,
    pub haptic_owner_methods: usize,
    pub resources: usize,
    pub haptic_table: usize,
    pub haptic_path: usize,
    pub find_haptic: usize,
    pub file_system: usize,
    pub file_key: usize,
    pub read_file: usize,
    pub free_asset_bytes: usize,
    pub haptic_loaders: [usize; 2],
}

impl Haptics {
    fn resolve(i: &Image) -> Option<Self> {
        let method = |pc, sig| i.check(i.branch(pc)?, sig);
        let owner = i.find(0x3fe6f3f3f4a0afef)?;
        let subscribe = method(owner + 0x3fc, 0x5f7444832fea2cf8)?;
        let play_haptic = i.check(i.reference(owner + 0x3e8)?, 0x5544805191698910)?;
        let haptic_path = i.reference(play_haptic + 0x28)?;
        i.wide_string(haptic_path, "Data/Balance/HapticEvents.dat")?;
        let file = i.find(0xf8aeed5193afae60)?;
        let read_file = method(file + 0x60, 0x95ca749ecfb813ed)?;
        method(read_file + 4, 0x6d692e09070c6bb2)?;
        i.find(0x57ff60e7fabd0194)?; // haptic backend destructor
        Some(Self {
            haptic_methods: i.table(subscribe + 0x12c, 5)?,
            play_haptic,
            haptic_owner_methods: i.table(owner + 0x24, 1)?,
            resources: method(play_haptic + 0x38, 0x2ad7583e09bc01e)?,
            haptic_table: method(play_haptic + 0x5c, 0xdf8a9c9cfe286c04)?,
            haptic_path,
            haptic_loaders: [
                i.check(i.reference(play_haptic + 0x3c)?, 0xaf63bd60ea01b7df)?,
                i.check(i.reference(play_haptic + 0x44)?, 0xaf63bd60ea01b7df)?,
            ],
            find_haptic: method(play_haptic + 0x74, 0x46fc21041c8558d7)?,
            file_system: method(file + 0x3c, 0x5c0a261586954f6d)?,
            file_key: method(file + 0x4c, 0x28fad1a2dc187254)?,
            read_file,
            free_asset_bytes: method(file + 0x78, 0xbb625c4ad52deb7d)?,
        })
    }
}

#[test]
#[ignore = "make patch-check reads the installed client without launching it"]
fn installed_interfaces() {
    let file = std::fs::read(std::env::var_os("GAME_EXECUTABLE").unwrap()).unwrap();
    let image = Image::parse(&file, 0, |_, off, size| file.get(off..)?.get(..size))
        .expect("cannot read arm64 client sections");
    assert!(
        image.find(FRAME_TARGET).is_some(),
        "frame target missing or ambiguous"
    );
    let input = Layout::resolve(&image).expect("controller interfaces changed or ambiguous");
    assert!(
        input.haptics.is_some(),
        "input matched but vibration interfaces changed"
    );
}
