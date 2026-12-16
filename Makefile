CC := xcrun --sdk macosx clang
CFLAGS := -arch arm64 -isysroot $(shell xcrun --sdk macosx --show-sdk-path) -mmacosx-version-min=13.0 -Isrc -O2 -Wall -Wextra -Werror
OBJC := $(CFLAGS) -fobjc-arc -framework GameController -framework Foundation
OUT := .build
.PHONY: all check test monitor
all: $(OUT)/monitor
$(OUT):
	mkdir -p $@
$(OUT)/monitor: src/Pad.m src/Pad.h tools/Monitor.m | $(OUT)
	$(CC) $(OBJC) $(filter %.m,$^) -o $@
monitor: $(OUT)/monitor
	$< 30
$(OUT)/pad-tests: src/Pad.m src/Pad.h tests/PadTests.m | $(OUT)
	$(CC) $(OBJC) -DPAD_TESTING $(filter %.m,$^) -o $@
$(OUT)/smoke: src/Pad.m src/Pad.h tests/PadTests.m | $(OUT)
	$(CC) $(OBJC) $(filter %.m,$^) -o $@
$(OUT)/client-tests: src/Client.c src/Client.h src/Pad.h tests/ClientTests.c | $(OUT)
	$(CC) $(CFLAGS) -std=c11 $(filter %.c,$^) -o $@
test: $(OUT)/pad-tests $(OUT)/smoke $(OUT)/client-tests $(OUT)/backend-tests $(OUT)/hud-tests
	$(OUT)/pad-tests
	$(OUT)/smoke
	$(OUT)/client-tests
	$(OUT)/backend-tests
	$(OUT)/hud-tests
check: all test
$(OUT)/backend-tests: src/Backend.c src/Backend.h src/Client.c src/Client.h src/Pad.h tests/BackendTests.c | $(OUT)
	$(CC) $(CFLAGS) -std=c11 $(filter %.c,$^) -o $@
$(OUT)/hud-tests: tests/HudTests.c src/Settings.c src/Settings.h src/Build.h | $(OUT)
	$(CC) $(CFLAGS) -std=c11 $< -o $@

SOURCES := src/Bridge.m src/Settings.c src/Backend.c src/Client.c src/Pad.m
HEADERS := src/Build.h src/Settings.h src/Backend.h src/Client.h src/Pad.h
LIB := $(OUT)/PoE2Gamepad.dylib
all: $(LIB)
$(LIB): $(SOURCES) $(HEADERS) | $(OUT)
	$(CC) $(OBJC) -framework AppKit -fvisibility=hidden -dynamiclib -Wl,-install_name,@rpath/PoE2Gamepad.dylib $(SOURCES) -o $@
	codesign --verify $@

LAUNCHER := $(OUT)/launcher
APP_FLAGS := $(OBJC) -Ilauncher -framework UniformTypeIdentifiers -framework AppKit -framework Security
.PHONY: app package
$(LAUNCHER): | $(OUT)
	mkdir -p $@
$(LAUNCHER)/Gamepad.icns: launcher/Icon.svg tools/build-icon | $(LAUNCHER)
	tools/build-icon
$(LAUNCHER)/PoE2GamepadLauncher: launcher/Main.m launcher/Game.m launcher/Game.h src/Build.h | $(LAUNCHER)
	$(CC) $(APP_FLAGS) $(filter %.m,$^) -o $@
$(LAUNCHER)/game-tests: tests/GameTests.m launcher/Game.m launcher/Game.h src/Build.h | $(LAUNCHER)
	$(CC) $(APP_FLAGS) $< -o $@
app: $(LAUNCHER)/PoE2GamepadLauncher $(LAUNCHER)/Gamepad.icns $(LIB) launcher/Info.plist
	tools/package-launcher
package: app
$(LAUNCHER)/ui-tests: tests/LauncherTests.m launcher/Main.m launcher/Game.h src/Build.h | $(LAUNCHER)
	$(CC) $(APP_FLAGS) $< -o $@
.PHONY: launcher-check
launcher-check: $(LAUNCHER)/PoE2GamepadLauncher $(LAUNCHER)/Gamepad.icns $(LAUNCHER)/ui-tests $(LAUNCHER)/game-tests $(LIB)
	plutil -lint launcher/Info.plist
	$(LAUNCHER)/game-tests
	$(LAUNCHER)/ui-tests
check: launcher-check

.PHONY: release-tag-check
release-tag-check:
	tests/release-tag.sh
check: release-tag-check
