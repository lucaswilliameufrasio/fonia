ARCH := $(shell uname -m)
TARGET := $(ARCH)-apple-macos14.4
APP := build/Fonia.app
BIN := $(APP)/Contents/MacOS/Fonia
.PHONY: build
build: $(BIN)

SWIFT := ProductLogic.swift DeviceCatalog.swift SourceIdentity.swift VoiceEffects.swift VoiceRoute.swift VirtualMicSetup.swift CallMix.swift Hotkeys.swift UpdateCheck.swift Mixer.swift Voice.swift Soundboard.swift Fonia.swift
$(BIN): $(SWIFT) Audio.m Audio.h Info.plist Makefile brand/Fonia.icns
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	xcrun clang -target $(TARGET) -fobjc-arc -Wall -Werror -c Audio.m -o build/Audio.o
	xcrun swiftc -target $(TARGET) -O -parse-as-library -import-objc-header Audio.h $(SWIFT) build/Audio.o -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework Security -o "$(BIN)"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp brand/Fonia.icns "$(APP)/Contents/Resources/Fonia.icns"
	codesign --force --sign - "$(APP)"

.PHONY: check check-offline
check: check-offline
	build/route-checks
	build/sound-checks --playback

check-offline: build
	plutil -lint Info.plist
	codesign --verify --strict "$(APP)"
	xcrun clang -target $(TARGET) -fobjc-arc -Wall -Werror AudioChecks.m -framework CoreAudio -framework Foundation -framework AudioToolbox -o build/audio-checks
	build/audio-checks
	xcrun swiftc -target $(TARGET) -parse-as-library ProductLogic.swift LogicChecks.swift -o build/logic-checks
	build/logic-checks
	xcrun swiftc -target $(TARGET) -parse-as-library VoiceEffects.swift VoiceChecks.swift -framework AudioToolbox -framework AVFAudio -o build/voice-checks
	build/voice-checks
	xcrun swiftc -target $(TARGET) -parse-as-library -import-objc-header Audio.h ProductLogic.swift SourceIdentity.swift IdentityChecks.swift build/Audio.o -framework CoreAudio -framework AudioToolbox -o build/identity-checks
	build/identity-checks
	xcrun swiftc -target $(TARGET) -parse-as-library -import-objc-header Audio.h ProductLogic.swift VoiceRoute.swift VirtualMicSetup.swift VoiceEffects.swift RouteChecks.swift build/Audio.o -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework CryptoKit -o build/route-checks
	build/route-checks --offline
	xcrun swiftc -target $(TARGET) -parse-as-library -import-objc-header Audio.h ProductLogic.swift DeviceCatalog.swift VoiceEffects.swift VoiceRoute.swift VirtualMicSetup.swift CallMix.swift Hotkeys.swift Voice.swift Soundboard.swift SoundChecks.swift build/Audio.o -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework CryptoKit -o build/sound-checks
	build/sound-checks

.PHONY: universal build-arch
build-arch:
	mkdir -p build/arch-$(ARCH)
	xcrun clang -target $(TARGET) -fobjc-arc -Wall -Werror -c Audio.m -o build/arch-$(ARCH)/Audio.o
	xcrun swiftc -target $(TARGET) -O -parse-as-library -import-objc-header Audio.h $(SWIFT) build/arch-$(ARCH)/Audio.o -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework Security -o build/arch-$(ARCH)/Fonia

universal:
	$(MAKE) build-arch ARCH=arm64
	$(MAKE) build-arch ARCH=x86_64
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	lipo -create build/arch-arm64/Fonia build/arch-x86_64/Fonia -output "$(BIN)"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp brand/Fonia.icns "$(APP)/Contents/Resources/Fonia.icns"
	codesign --force --sign - "$(APP)"

.PHONY: release
.PHONY: diagnostics
diagnostics: build
	xcrun swiftc -target $(TARGET) -import-objc-header Audio.h MixerDiagnostics.swift build/Audio.o -framework CoreAudio -framework AudioToolbox -o build/mixer-diagnostics
	build/mixer-diagnostics

release:
	$(MAKE) check-offline
	$(MAKE) universal
	FONIA_SKIP_REBUILD=1 /bin/zsh release/notarize.zsh
