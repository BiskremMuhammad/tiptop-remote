# Build products stay out of this folder: Desktop may sync to iCloud, which breaks code signing.
CACHE := $(HOME)/Library/Caches/RemoteDesk
APP := $(CACHE)/mac/Build/Products/Release/RemoteDesk.app

.PHONY: test mac run install package
test:
	cd packages/RemoteKit && swift test --scratch-path $(CACHE)/swiftpm

mac:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/RemoteDesk.xcodeproj -scheme RemoteDesk -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac -quiet build

run: mac
	open $(APP)

package: mac
	mkdir -p dist && rm -f dist/RemoteDesk-mac.zip
	ditto -c -k --keepParent $(APP) dist/RemoteDesk-mac.zip

install: mac
	mkdir -p $(HOME)/Applications && rm -rf $(HOME)/Applications/RemoteDesk.app && ditto $(APP) $(HOME)/Applications/RemoteDesk.app
