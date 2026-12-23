# Build products stay out of this folder: Desktop may sync to iCloud, which breaks code signing.
CACHE := $(HOME)/Library/Caches/Tiptop
APP := $(CACHE)/mac/Build/Products/Release/Tiptop Remote.app

.PHONY: demo test mac ios run install package version
# Stamp today's date as the version. MAJOR moves only on the owner's word. See VERSIONING.md.
version:
	@major=$$(sed -nE 's/.*MARKETING_VERSION: "([0-9]+)\..*/\1/p' apps/mac/project.yml); \
	v="$$major.$$(date +%y).$$(date +%-m%d)"; \
	sed -i '' -E "s/(MARKETING_VERSION: )\"[^\"]*\"/\1\"$$v\"/" apps/mac/project.yml apps/ios/project.yml; \
	echo "Version $$v"

test:
	cd packages/RemoteKit && swift test --scratch-path $(CACHE)/swiftpm

mac:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac -quiet build

# Checks that the iPhone and iPad app builds, unsigned. To run it, open apps/ios/Tiptop.xcodeproj.
ios:
	cd apps/ios && xcodegen generate --quiet
	xcodebuild -project apps/ios/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=iOS" -derivedDataPath $(CACHE)/ios-release CODE_SIGNING_ALLOWED=NO -quiet build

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
