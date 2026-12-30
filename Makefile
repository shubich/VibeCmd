APP := dist/VibeCmd.app
ICON := .build/VibeCmd.iconset

.PHONY: app test
app:
	swift build -c release
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	install -m 755 "$$(swift build -c release --show-bin-path)/VibeCmd" $(APP)/Contents/MacOS/VibeCmd
	cp Resources/Info.plist $(APP)/Contents/
	swift Tools/Icon.swift $(ICON)
	iconutil -c icns $(ICON) -o $(APP)/Contents/Resources/VibeCmd.icns
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

test:
	swift test
