# Build products stay out of this folder: Desktop may sync to iCloud, which breaks code signing.
CACHE := $(HOME)/Library/Caches/Tiptop
APP := $(CACHE)/mac/Build/Products/Release/Tiptop Remote.app
# Homebrew's rustup keeps cargo out of the usual PATH.
export PATH := $(PATH):$(HOME)/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin

.PHONY: release demo test trial phone android-trial mac ios android run install package version server test-accounts
# Stamp today's date as the version. MAJOR moves only on the owner's word. See VERSIONING.md.
version:
	@major=$$(sed -nE 's/.*MARKETING_VERSION: "([0-9]+)\..*/\1/p' apps/mac/project.yml); \
	v="$$major.$$(date +%y).$$(date +%-m%d)"; \
	sed -i '' -E "s/(MARKETING_VERSION: )\"[^\"]*\"/\1\"$$v\"/" apps/mac/project.yml apps/ios/project.yml; \
	echo "Version $$v"

test:
	cd packages/RemoteKit && swift test --scratch-path $(CACHE)/swiftpm

# Google's client ids, which aren't secret: GOOGLE_APPLE (type iOS), GOOGLE_WEB (for Android) and GOOGLE_DESKTOP (for Windows). Git ignores this file.
-include google.local.mk
comma := ,

# A development server for this network. With Google's client ids it takes real Google accounts. Without them anyone can sign in as anyone, so never use that for real devices.
LAN := $(shell ipconfig getifaddr en0 2>/dev/null || echo 127.0.0.1)
# Which server the trial copies use. Set SERVER in google.local.mk for a real one, such as https://api.example.com.
SERVER ?= http://$(LAN):8080
server:
	mkdir -p $(CACHE)
	TIPTOP_HOST=$(LAN),127.0.0.1 TIPTOP_LISTEN=$(LAN):8080 CARGO_TARGET_DIR=$(CACHE)/cargo \
		$(if $(GOOGLE_APPLE),TIPTOP_GOOGLE_CLIENT_IDS=$(GOOGLE_APPLE)$(comma)$(GOOGLE_WEB)$(comma)$(GOOGLE_DESKTOP) TIPTOP_APPLE_CLIENT_IDS=com.biskremer.tiptop TIPTOP_DATABASE=$(CACHE)/google-server.db cargo run -p tiptop-server,TIPTOP_DATABASE=$(CACHE)/dev-server.db cargo run -p tiptop-server -- --test-provider)

# The app's account code against a real server, on this Mac only.
test-accounts:
	CARGO_TARGET_DIR=$(CACHE)/cargo cargo build -q -p tiptop-server
	@rm -f $(CACHE)/test-server.db*; \
	TIPTOP_LOOSE_LIMITS=1 TIPTOP_HOST=127.0.0.1 TIPTOP_LISTEN=127.0.0.1:8748 TIPTOP_DATABASE=$(CACHE)/test-server.db $(CACHE)/cargo/debug/tiptop-server --test-provider & server=$$!; \
	trap "kill $$server" EXIT; sleep 1; cd packages/RemoteKit && TIPTOP_TEST_DATABASE=$(CACHE)/test-server.db TIPTOP_TEST_SERVER=http://127.0.0.1:8748 swift test --scratch-path $(CACHE)/swiftpm --filter AccountServerTests

mac:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac -quiet build

# Checks that the iPhone and iPad app builds, unsigned. To run it, open apps/ios/Tiptop.xcodeproj.
ios:
	cd apps/ios && xcodegen generate --quiet
	xcodebuild -project apps/ios/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=iOS" -derivedDataPath $(CACHE)/ios-release CODE_SIGNING_ALLOWED=NO -quiet build

# The Android app with the engine inside. See apps/android/README.md for what it needs.
android:
	cd apps/android && ./gradlew :app:assembleDebug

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

# A copy for trying accounts on your own Macs, with Google if google.local.mk is there and a test account if not. Keep "make server" running on this Mac meanwhile, unless SERVER is another one.
trial:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac-trial \
		'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' $(if $(GOOGLE_APPLE),TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE),TIPTOP_TEST_SIGN_IN=YES) -quiet build
	mkdir -p dist
	ditto -c -k --keepParent "$(CACHE)/mac-trial/Build/Products/Release/Tiptop Remote.app" dist/Tiptop-mac-trial.zip

# The copy for people: signed with the Developer ID and scanned by Apple, so it opens without a warning. Needs SERVER, and Xcode signed in to the team.
# Only from main exactly as it is at GitHub, so that everyone can see what they got. Its zip has a name of its own, because the one of "make package" isn't scanned.
RELEASE := $(CACHE)/mac-release
release:
	@test -z "$$(git status --porcelain)" || { echo "There are changes that aren't committed. A release is made only from main as it is at GitHub."; exit 1; }
	@git fetch -q origin main && test "$$(git rev-parse HEAD)" = "$$(git rev-parse FETCH_HEAD)" || { echo "This isn't main as it is at GitHub. A release is made only from that."; exit 1; }
	@case "$(SERVER)" in https://*) ;; *) echo "Set SERVER to the real server first."; exit 1;; esac
	cd apps/mac && xcodegen generate --quiet
	rm -rf $(RELEASE) && mkdir -p $(RELEASE) dist
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac-trial \
		-archivePath $(RELEASE)/Tiptop.xcarchive 'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE) -quiet archive
	plutil -create xml1 $(RELEASE)/export.plist
	plutil -insert method -string developer-id $(RELEASE)/export.plist
	plutil -insert destination -string upload $(RELEASE)/export.plist
	plutil -insert signingStyle -string manual $(RELEASE)/export.plist
	plutil -insert signingCertificate -string "Developer ID Application" $(RELEASE)/export.plist
	plutil -insert teamID -string "$$(sed -nE 's/^DEVELOPMENT_TEAM *= *([A-Z0-9]+).*/\1/p' apps/mac/Config/Signing.local.xcconfig)" $(RELEASE)/export.plist
	xcodebuild -exportArchive -archivePath $(RELEASE)/Tiptop.xcarchive -exportOptionsPlist $(RELEASE)/export.plist -exportPath $(RELEASE)/sent
	@echo "Apple is scanning it. This takes a few minutes."
	@for try in $$(seq 60); do \
		xcodebuild -exportNotarizedApp -archivePath $(RELEASE)/Tiptop.xcarchive -exportPath $(RELEASE)/ready >$(RELEASE)/scan.log 2>&1 && break; sleep 20; \
	done; test -d "$(RELEASE)/ready/Tiptop Remote.app" || { tail -5 $(RELEASE)/scan.log; exit 1; }
	xcrun stapler validate -q "$(RELEASE)/ready/Tiptop Remote.app"
	spctl --assess --type execute -v "$(RELEASE)/ready/Tiptop Remote.app"
	rm -f dist/Tiptop-mac-release.zip && ditto -c -k --keepParent "$(RELEASE)/ready/Tiptop Remote.app" dist/Tiptop-mac-release.zip

# The same for your own iPhone or iPad, connected by cable and unlocked: builds it, signed by your team, and installs it.
phone:
	cd apps/ios && xcodegen generate --quiet
	xcodebuild -project apps/ios/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=iOS" -derivedDataPath $(CACHE)/ios-trial -allowProvisioningUpdates \
		'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' $(if $(GOOGLE_APPLE),TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE) TIPTOP_APPLE_SIGN_IN=YES,TIPTOP_TEST_SIGN_IN=YES) -quiet build
	xcrun devicectl device install app --device "$(PHONE)" "$(CACHE)/ios-trial/Build/Products/Release-iphoneos/Tiptop Remote.app"

# The same for Android phones and tablets: dist/Tiptop-android-trial.apk, installed with "adb install -r".
android-trial:
	cd apps/android && ./gradlew :app:assembleDebug -Ptiptop.server=$(SERVER) -Ptiptop.google.client=$(GOOGLE_WEB)
	mkdir -p dist && cp $(CACHE)/android/app/outputs/apk/debug/app-debug.apk dist/Tiptop-android-trial.apk

install: mac
	mkdir -p $(HOME)/Applications && rm -rf "$(HOME)/Applications/Tiptop Remote.app" && ditto "$(APP)" "$(HOME)/Applications/Tiptop Remote.app"
