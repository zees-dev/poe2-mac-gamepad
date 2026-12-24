CC := xcrun --sdk macosx clang
OUT := .build
export MACOSX_DEPLOYMENT_TARGET := 13.0
export CARGO_TARGET_DIR := $(abspath $(OUT)/cargo)
OBJC := -arch arm64 -isysroot $(shell xcrun --sdk macosx --show-sdk-path) -Isrc -I$(OUT) -O2 -Wall -Wextra -Werror -fobjc-arc -framework GameController -framework Foundation
CORE := $(OUT)/cargo/release/libpoe2_gamepad.a
PATCH := $(OUT)/Patch.h
LIB := $(OUT)/PoE2Gamepad.dylib
LAUNCHER := $(OUT)/launcher
APP_FLAGS := $(OBJC) -Ilauncher -framework UniformTypeIdentifiers -framework AppKit -framework Security
.PHONY: all check test patch-check monitor app package launcher-check release-tag-check
all: $(LIB) $(OUT)/monitor $(OUT)/check-client

$(OUT) $(LAUNCHER):
	mkdir -p $@

$(PATCH): src/patch.rs tools/identity.rs | $(OUT)
	rustc --edition 2021 tools/identity.rs -o $(OUT)/identity
	$(OUT)/identity > $@.tmp && mv $@.tmp $@

$(CORE): Cargo.toml Cargo.lock $(wildcard src/*.rs) Makefile | $(OUT)
	cargo rustc --locked --offline --release --lib -- --remap-path-prefix="$$(rustc --print sysroot)=/rust"

$(LIB): src/Alloc.m src/Bridge.m src/Haptics.m src/Pad.m src/Pad.h src/Alloc.h $(CORE) $(PATCH) | $(OUT)
	$(CC) $(OBJC) -framework AppKit -framework CoreHaptics -fvisibility=hidden -dynamiclib -Wl,-install_name,@rpath/PoE2Gamepad.dylib -Wl,-S,-dead_strip,-no_exported_symbols $(filter %.m,$^) $(CORE) -o $@
	codesign --verify $@

$(OUT)/monitor: src/Pad.m src/Pad.h tools/Monitor.m $(CORE) | $(OUT)
	$(CC) $(OBJC) -Wl,-dead_strip $(filter %.m,$^) $(CORE) -o $@
monitor: $(OUT)/monitor
	$< 30

$(OUT)/pad-tests $(OUT)/smoke: src/Pad.m src/Pad.h tests/PadTests.m $(CORE) | $(OUT)
	$(CC) $(OBJC) $(if $(filter $(OUT)/pad-tests,$@),-DPAD_TESTING) -Wl,-dead_strip $(filter %.m,$^) $(CORE) -o $@
$(OUT)/haptics-tests: tests/HapticsTests.m src/Haptics.m | $(OUT)
	$(CC) $(OBJC) -framework AppKit -framework CoreHaptics $^ -o $@
# Signed like the client: hardened runtime with the same two entitlements.
$(OUT)/alloc-tests: tests/AllocTests.m tests/game.entitlements | $(OUT)
	$(CC) $(OBJC) $< -o $@
	codesign -f -s - -o runtime --entitlements tests/game.entitlements $@
test: $(OUT)/pad-tests $(OUT)/smoke $(OUT)/haptics-tests $(OUT)/alloc-tests $(LIB)
	cargo test --locked --offline --lib
	$(OUT)/pad-tests
	$(OUT)/smoke
	$(OUT)/haptics-tests
	$(OUT)/alloc-tests 0
	DYLD_INSERT_LIBRARIES=$(abspath $(LIB)) $(OUT)/alloc-tests 1

$(OUT)/check-client: tools/Check.m launcher/Game.m launcher/Game.h $(PATCH) | $(OUT)
	$(CC) $(APP_FLAGS) $(filter %.m,$^) -o $@
patch-check:
	@exe=$$(tools/verify-client "$${GAME_APP:-}") && GAME_EXECUTABLE="$$exe" cargo test --release --locked --offline --lib layout::installed_interfaces -- --ignored
	@$(MAKE) -s test

$(LAUNCHER)/Gamepad.icns: launcher/Icon.svg tools/build-icon | $(LAUNCHER)
	tools/build-icon
$(LAUNCHER)/PoE2GamepadLauncher: launcher/Main.m launcher/Game.m launcher/Game.h $(PATCH) | $(LAUNCHER)
	$(CC) $(APP_FLAGS) $(filter %.m,$^) -o $@
$(LAUNCHER)/game-tests: tests/GameTests.m launcher/Game.m launcher/Game.h $(PATCH) | $(LAUNCHER)
	$(CC) $(APP_FLAGS) $< -o $@
app: $(LAUNCHER)/PoE2GamepadLauncher $(LAUNCHER)/Gamepad.icns $(LIB) launcher/Info.plist
	tools/package-launcher
package: app
$(LAUNCHER)/ui-tests: tests/LauncherTests.m launcher/Main.m launcher/Game.h $(PATCH) | $(LAUNCHER)
	$(CC) $(APP_FLAGS) $< -o $@
launcher-check: $(LAUNCHER)/PoE2GamepadLauncher $(LAUNCHER)/Gamepad.icns $(LAUNCHER)/ui-tests $(LAUNCHER)/game-tests $(LIB)
	plutil -lint launcher/Info.plist
	$(LAUNCHER)/game-tests
	$(LAUNCHER)/ui-tests
release-tag-check:
	tests/release-tag.sh
	tests/release-workflow.sh
check: all test launcher-check release-tag-check
