# Build products stay out of this folder: Desktop may sync to iCloud, which breaks code signing.
CACHE := $(HOME)/Library/Caches/Tiptop
APP := $(CACHE)/mac/Build/Products/Release/Tiptop Remote.app

.PHONY: demo test mac run install package
test:
	cd packages/RemoteKit && swift test --scratch-path $(CACHE)/swiftpm

mac:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac -quiet build

# The real app with pretend computers: see every screen on one Mac. The PIN is 246810; DEMO=pin skips to it.
DEMO ?= 1
demo:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Debug -destination "platform=macOS" -derivedDataPath $(CACHE)/mac-debug -quiet build
	TIPTOP_DEMO=$(DEMO) "$(CACHE)/mac-debug/Build/Products/Debug/Tiptop Remote.app/Contents/MacOS/Tiptop Remote"

run: mac
	open "$(APP)"

package: mac
	mkdir -p dist && rm -f dist/Tiptop-mac.zip
	ditto -c -k --keepParent "$(APP)" dist/Tiptop-mac.zip

install: mac
	mkdir -p $(HOME)/Applications && rm -rf "$(HOME)/Applications/Tiptop Remote.app" && ditto "$(APP)" "$(HOME)/Applications/Tiptop Remote.app"
