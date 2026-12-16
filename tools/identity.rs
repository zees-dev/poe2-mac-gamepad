// Compile the same Rust constants for the native adapters, without parsing source.
#[allow(dead_code)]
#[path = "../src/patch.rs"]
mod patch;

fn main() {
    macro_rules! defines {
        ($($name:ident),*) => {
            $(println!("#define {} {:?}", stringify!($name), patch::$name);)*
        };
    }
    defines!(
        POE_NAME,
        POE_BUNDLE,
        POE_TEAM,
        POE_BUILD,
        POE_UUID,
        POE_SHA256,
        POE_BRIDGE,
        POE_TICK,
        POE_ENCODING,
        UPDATE_CLIENT
    );
}
