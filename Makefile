# Build products stay out of this folder: Desktop may sync to iCloud, which breaks code signing.
CACHE := $(HOME)/Library/Caches/Tiptop
# One for each copy of this repository. In a shared one, cargo takes what another copy built for its own, and tests that.
RUST := $(CACHE)/cargo-$(notdir $(CURDIR))
APP := $(CACHE)/mac/Build/Products/Release/Tiptop Remote.app
# Homebrew's rustup keeps cargo out of the usual PATH.
export PATH := $(PATH):$(HOME)/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin

.PHONY: testflight testflight-upload test-store-check sparkle test-updates update-key feed licences chip-guard test-looks test-testers test-closing test-opening speed profile test-keychain release demo test trial phone android-trial android-values android-release android-sign android-sign-bundle mac ios android run install package version server test-accounts suites-ran
# Stamp today's date as the version. MAJOR moves only on the owner's word. See VERSIONING.md.
version:
	@major=$$(sed -nE 's/.*MARKETING_VERSION: "([0-9]+)\..*/\1/p' apps/mac/project.yml); \
	v="$$major.$$(date +%y).$$(date +%-m%d)"; \
	sed -i '' -E "s/(MARKETING_VERSION: )\"[^\"]*\"/\1\"$$v\"/" apps/mac/project.yml apps/ios/project.yml; \
	echo "Version $$v"

# Writes licences/android.txt: what that app has to say about the open source inside it. Fails when a licence is missing or doesn't fit.
# And licences/mac.txt. GitHub's Windows run makes licences/windows.txt, because only there is everything that is inside. The iPhone app has nothing to show.
licences:
	python3 licences/test_licences.py
	python3 licences/licences.py

# Before anything that runs tests, in GitHub's checks too.
chip-guard:
	@! grep -rn "SecureEnclave" packages/RemoteKit/Tests apps/mac/Tests --include='*.swift' --exclude=FreshKeysOnly.swift \
		|| { echo "Tests only reach the real chip through FreshKeysOnly. Damaged key data in it has crashed a whole Mac."; exit 1; }

test: chip-guard test-looks
	cd packages/RemoteKit && swift test --scratch-path $(CACHE)/swiftpm
	@$(MAKE) speed

# How fast a picture gets through, with nothing else running, after the tests were built. GitHub builds them elsewhere and sets TESTS.
# It counts what was measured, because a filter that finds no test passes.
TESTS ?= $(CACHE)/swiftpm
SPEED_TESTS ?= VideoTests/(picturesSurviveTheWholeTripQuickly|aSlowSenderIsNoticed)
speed:
	@mkdir -p $(CACHE)
	@cd packages/RemoteKit && TIPTOP_ALONE=1 swift test --skip-build --scratch-path "$(TESTS)" --filter '$(SPEED_TESTS)' > $(CACHE)/speed.txt 2>&1; ended=$$?; cat $(CACHE)/speed.txt; exit $$ended
	@[ `grep -o 'SPEED ' $(CACHE)/speed.txt | wc -l` -eq 4 ] || { echo "Not all four speeds were measured."; exit 1; }
	@cd packages/RemoteKit && TIPTOP_ALONE=1 swift test --skip-build --scratch-path "$(TESTS)" --filter 'StillPictureTests/(aStillPage|smallAndSingle|aPage)|NarrowSenderTests' --no-parallel > $(CACHE)/sharp.txt 2>&1; ended=$$?; cat $(CACHE)/sharp.txt; exit $$ended
	@grep -q 'SHARP ' $(CACHE)/sharp.txt || { echo "The sharpness wasn't measured."; exit 1; }

# Every device picture stands on the same line on a phone. Uses the app's own code, without a simulator.
# GitHub runs this one, and with it the test of the testers' link.
test-looks: test-testers test-closing
	mkdir -p $(CACHE)/looks && ln -sfn $(CURDIR)/apps/mac/Resources/Devices $(CACHE)/looks/Devices
	swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14 -o $(CACHE)/looks/looks apps/apple/DeviceLook.swift apps/apple/DeviceShape.swift apps/apple/Theme.swift apps/mac/Tests/looks.swift
	$(CACHE)/looks/looks

# Closing the window closes the open computer, and opening it again asks. The app's own window with the demo's computers, never on the screen.
test-closing: sparkle
	apps/mac/Tests/closing.sh $(SPARKLE) $(CACHE)/closing

# The link that a tester gets by mail, and the list on the website that says whose counts.
test-testers:
	mkdir -p $(CACHE)/testers
	swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14 -o $(CACHE)/testers/testers apps/mac/Sources/TestVersions.swift apps/mac/Tests/testers.swift
	$(CACHE)/testers/testers

# What isn't secret of Google's: the client ids GOOGLE_APPLE (type iOS), GOOGLE_WEB (for Android) and GOOGLE_DESKTOP (for Windows), and FIREBASE_APP,
# FIREBASE_KEY, FIREBASE_PROJECT and FIREBASE_NUMBER for notifications on Android. Git ignores this file.
-include google.local.mk
comma := ,
space := $(subst ,, )

# A development server for this network. With Google's client ids it takes real Google accounts. Without them anyone can sign in as anyone, so never use that for real devices.
LAN := $(shell ipconfig getifaddr en0 2>/dev/null || echo 127.0.0.1)
# Which server the trial copies use. Set SERVER in google.local.mk for a real one, such as https://api.example.com.
SERVER ?= http://$(LAN):8080
server:
	mkdir -p $(CACHE)
	TIPTOP_HOST=$(LAN),127.0.0.1 TIPTOP_LISTEN=$(LAN):8080 CARGO_TARGET_DIR=$(RUST) \
		$(if $(GOOGLE_APPLE),TIPTOP_GOOGLE_CLIENT_IDS=$(GOOGLE_APPLE)$(comma)$(GOOGLE_WEB)$(comma)$(GOOGLE_DESKTOP) TIPTOP_APPLE_CLIENT_IDS=com.biskremer.tiptop TIPTOP_DATABASE=$(CACHE)/google-server.db cargo run -p tiptop-server,TIPTOP_DATABASE=$(CACHE)/dev-server.db cargo run -p tiptop-server -- --test-provider)

# The app's account code against a real server, and Swift against Rust, on this Mac only.
# The tests take the newest Rust program in that folder, debug or release. Cargo leaves the date alone when nothing changed, so touch
# makes sure that it is the one from here.
test-accounts: chip-guard
	CARGO_TARGET_DIR=$(RUST) cargo build -q --locked -p tiptop-server --bins --example apple
	CARGO_TARGET_DIR=$(RUST) cargo build -q --locked -p tiptop-engine --example peer --example member
	@cd $(RUST)/debug/examples && touch apple peer member
	@set -o pipefail; rm -f $(CACHE)/test-server.db*; \
	TIPTOP_LOOSE_LIMITS=1 TIPTOP_HOST=127.0.0.1 TIPTOP_LISTEN=127.0.0.1:8748 TIPTOP_DATABASE=$(CACHE)/test-server.db $(RUST)/debug/tiptop-server --test-provider & server=$$!; \
	trap "kill $$server" EXIT; sleep 1; cd packages/RemoteKit && env -u TIPTOP_ENGINE_PEER CARGO_TARGET_DIR=$(RUST) TIPTOP_TEST_DATABASE=$(CACHE)/test-server.db TIPTOP_TEST_SERVER=http://127.0.0.1:8748 swift test --scratch-path $(CACHE)/swiftpm --filter '$(subst $(space),|,$(RUST_SUITES))' 2>&1 | tee $(CACHE)/test-accounts.txt
	@$(MAKE) suites-ran TESTED=$(CACHE)/test-accounts.txt

# These need a Rust program or the server, and are skipped without it. That counts as passed, so this looks whether they really ran.
RUST_SUITES := AccountServerTests AppleSignInTests RustAccountTests RustInteropTests
suites-ran:
	@for suite in $(RUST_SUITES); do grep -q "Suite $$suite passed" "$(TESTED)" || { echo "$$suite didn't run, or didn't pass."; exit 1; }; done

# The team, certificate and profile that sign the Mac app, from Signing.local.xcconfig.
signing = $(shell sed -nE 's/^$(1) *= *(.*[^ ]) *$$/\1/p' apps/mac/Config/Signing.local.xcconfig 2>/dev/null)
profile:
	@test -n "$(call signing,TIPTOP_PROFILE)" || { echo "The Mac app needs a provisioning profile to keep its keys in the keychain. See apps/mac/Config/Signing.example.xcconfig."; exit 1; }

# Looks at the finished app, because one that is signed wrongly looks the same: it must have its own place in the keychain,
# and other programs must not be able to attach to it and read the keys from its memory.
define check-signature
	@rights=$$(codesign -d --entitlements - --xml "$(1)" 2>/dev/null); \
	case "$$rights" in *get-task-allow*) echo "Other programs could read the keys from the memory of this copy (get-task-allow)."; exit 1;; esac; \
	test "$$(echo "$$rights" | plutil -extract keychain-access-groups.0 raw -o - - 2>/dev/null)" = "$(call signing,DEVELOPMENT_TEAM).com.biskremer.tiptop" \
		&& test -f "$(1)/Contents/embedded.provisionprofile" || { echo "This copy can't keep its keys in the keychain: it was signed without the entitlement or the profile."; exit 1; }; \
	push=$$(echo "$$rights" | plutil -extract 'com\.apple\.developer\.aps-environment' raw -o - - 2>/dev/null); \
	case "$$(plutil -extract TiptopPush raw -o - "$(1)/Contents/Info.plist" 2>/dev/null)$$push" in YESproduction|YESdevelopment|NO*) ;; *) \
		echo "This copy says that it gets notifications from Apple (TIPTOP_PUSH), but it was signed without the right to."; exit 1;; esac
endef

mac: profile
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac -quiet build
	$(call check-signature,$(APP))

# Tries keeping keys in the real keychain, signed like the app but with keys made for this test. And that another program can't get at them.
test-keychain: chip-guard mac
	mkdir -p $(CACHE)/keychain-test && apps/mac/Tests/keychain.sh "$(APP)" $(CACHE)/keychain-test

# Sparkle's own tools, in the version that apps/mac/project.yml names. They come with the package.
SPARKLE := $(CACHE)/packages/artifacts/sparkle/Sparkle
sparkle:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -resolvePackageDependencies -clonedSourcePackagesDirPath $(CACHE)/packages -quiet
	@test -x $(SPARKLE)/bin/generate_appcast

# A changed, foreign or older version is refused, and a good one waits until nobody is busy. With keys that are thrown away. Takes two minutes.
test-updates: sparkle
	apps/mac/Tests/release-number.sh
	apps/mac/Tests/updates.sh $(SPARKLE) $(CACHE)/test-updates

# Once, by the owner: makes the key that signs updates, takes it over the clipboard into the password manager, and shows its public half for
# TIPTOP_UPDATE_KEY in apps/mac/Config/App.xcconfig. Nothing of it stays on this Mac. See VERSIONING.md.
update-key:
	@swift apps/mac/Scripts/update-key.swift

# The computer that was pressed is the one that opens, in the Mac app itself. It opens its window behind the others for a few minutes.
test-opening:
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Debug -destination "platform=macOS" -derivedDataPath $(CACHE)/mac-debug -quiet build
	apps/mac/Tests/opening.sh "$(CACHE)/mac-debug/Build/Products/Debug/Tiptop Remote.app"

# Checks that the iPhone and iPad app builds, unsigned. To run it, open apps/ios/Tiptop.xcodeproj.
ios:
	cd apps/ios && xcodegen generate --quiet
	xcodebuild -project apps/ios/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=iOS" -derivedDataPath $(CACHE)/ios-release CODE_SIGNING_ALLOWED=NO -quiet build

FIREBASE := $(foreach name,app key project number,-Ptiptop.firebase.$(name)=$(FIREBASE_$(shell echo $(name) | tr a-z A-Z)))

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
trial: profile
	cd apps/mac && xcodegen generate --quiet
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac-trial \
		'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' $(if $(GOOGLE_APPLE),TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE) TIPTOP_APPLE_SIGN_IN=YES,TIPTOP_TEST_SIGN_IN=YES) -quiet build
	$(call check-signature,$(CACHE)/mac-trial/Build/Products/Release/Tiptop Remote.app)
	mkdir -p dist
	ditto -c -k --keepParent "$(CACHE)/mac-trial/Build/Products/Release/Tiptop Remote.app" dist/Tiptop-mac-trial.zip

# The copy for people: signed with the Developer ID and scanned by Apple, so it opens without a warning. Needs SERVER, Xcode signed in to the team, and its Developer ID profile in Signing.local.xcconfig.
# Only from main exactly as it is at GitHub, so that everyone can see what they got. Or from BRANCH=release/…, when it must not take along what is new in main.
# Its zip has a name of its own, because the one of "make package" isn't scanned.
RELEASE := $(CACHE)/mac-release
UPDATES := https://updates.tiptop.biskremer.com/mac.xml
BRANCH := main
release: profile
	@apps/mac/Scripts/release-number.sh source "$(BRANCH)"
	@case "$(SERVER)" in https://*) ;; *) echo "Set SERVER to the real server first."; exit 1;; esac
	@test "$(call signing,TIPTOP_IDENTITY)" = "Developer ID Application" || { echo "A release needs TIPTOP_IDENTITY = Developer ID Application, and a profile of that kind. See apps/mac/Config/Signing.example.xcconfig."; exit 1; }
	cd apps/mac && xcodegen generate --quiet
	rm -rf $(RELEASE) && mkdir -p $(RELEASE) dist
	xcodebuild -project apps/mac/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=macOS" -derivedDataPath $(CACHE)/mac-trial \
		-archivePath $(RELEASE)/Tiptop.xcarchive 'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE) TIPTOP_APPLE_SIGN_IN=YES \
		'TIPTOP_UPDATES=$(subst //,/$$()/,$(UPDATES))' CURRENT_PROJECT_VERSION=$$(git rev-list --count HEAD) -quiet archive
	@apps/mac/Scripts/release-number.sh made "$(RELEASE)/Tiptop.xcarchive/Products/Applications/Tiptop Remote.app" "$$(git rev-list --count HEAD)"
	plutil -create xml1 $(RELEASE)/export.plist
	plutil -insert method -string developer-id $(RELEASE)/export.plist
	plutil -insert destination -string upload $(RELEASE)/export.plist
	plutil -insert signingStyle -string manual $(RELEASE)/export.plist
	plutil -insert signingCertificate -string "Developer ID Application" $(RELEASE)/export.plist
	plutil -insert teamID -string "$(call signing,DEVELOPMENT_TEAM)" $(RELEASE)/export.plist
	plutil -insert provisioningProfiles -dictionary $(RELEASE)/export.plist
	plutil -insert 'provisioningProfiles.com\.biskremer\.tiptop' -string "$(call signing,TIPTOP_PROFILE)" $(RELEASE)/export.plist
	$(call check-signature,$(RELEASE)/Tiptop.xcarchive/Products/Applications/Tiptop Remote.app)
	xcodebuild -exportArchive -archivePath $(RELEASE)/Tiptop.xcarchive -exportOptionsPlist $(RELEASE)/export.plist -exportPath $(RELEASE)/sent
	@echo "Apple is scanning it. This takes a few minutes."
	@for try in $$(seq 60); do \
		xcodebuild -exportNotarizedApp -archivePath $(RELEASE)/Tiptop.xcarchive -exportPath $(RELEASE)/ready >$(RELEASE)/scan.log 2>&1 && break; sleep 20; \
	done; test -d "$(RELEASE)/ready/Tiptop Remote.app" || { tail -5 $(RELEASE)/scan.log; exit 1; }
	$(call check-signature,$(RELEASE)/ready/Tiptop Remote.app)
	xcrun stapler validate -q "$(RELEASE)/ready/Tiptop Remote.app"
	spctl --assess --type execute -v "$(RELEASE)/ready/Tiptop Remote.app"
	rm -f dist/Tiptop-mac-release.zip && ditto -c -k --keepParent "$(RELEASE)/ready/Tiptop Remote.app" dist/Tiptop-mac-release.zip

# What brings that release to every Mac that has Tiptop: dist/updates, with the file for GitHub and the list. Uploads nothing.
# Asks for the update key from the password manager. Looks at the file itself first, because an update goes in without Gatekeeper's question.
FEED := dist/updates
feed: sparkle
	rm -rf $(FEED) $(RELEASE)/feed && mkdir -p $(FEED) $(RELEASE)/feed && ditto -x -k dist/Tiptop-mac-release.zip $(RELEASE)/feed
	$(call check-signature,$(RELEASE)/feed/Tiptop Remote.app)
	codesign --verify --deep --strict -R='anchor apple generic and identifier "com.biskremer.tiptop" and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "28ZZZUC7C5"' "$(RELEASE)/feed/Tiptop Remote.app"
	xcrun stapler validate -q "$(RELEASE)/feed/Tiptop Remote.app"
	@apps/mac/Scripts/feed.sh dist/Tiptop-mac-release.zip "$(RELEASE)/feed/Tiptop Remote.app" $(FEED) $(UPDATES) \
		"https://github.com/BiskremMuhammad/tiptop-remote/releases/download/mac%2FvVERSION%2BBUILD" $(SPARKLE) origin $(CRITICAL)

# The same for your own iPhone or iPad, connected by cable and unlocked: builds it, signed by your team, and installs it.
phone:
	cd apps/ios && xcodegen generate --quiet
	xcodebuild -project apps/ios/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=iOS" -derivedDataPath $(CACHE)/ios-trial -allowProvisioningUpdates \
		'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' $(if $(GOOGLE_APPLE),TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE) TIPTOP_APPLE_SIGN_IN=YES,TIPTOP_TEST_SIGN_IN=YES) -quiet build
	xcrun devicectl device install app --device "$(PHONE)" "$(CACHE)/ios-trial/Build/Products/Release-iphoneos/Tiptop Remote.app"

# The iPhone and iPad app for App Store Connect: builds and signs it, and looks at it. The same package serves TestFlight and the App Store. Sends nothing.
# Needs SERVER, and Xcode signed in to the team. The first time, Xcode makes a certificate and a profile for the store in the team's account at Apple.
# The team is given here, because the local file with it isn't in git, and with another team Xcode would make those there.
# Every commit has its own folder, so what was sent is still there.
STORE = $(CACHE)/testflight/$(shell git rev-parse --short=12 HEAD)
# Puts what the finished apps know at GitHub as variables, for release.yml, and one SHA-256 over all of them into .github/release/values.sha256, which goes to main in a pull request.
# Checks them first, and shows none.
release-values: export SERVER := $(SERVER)
release-values: export GOOGLE_APPLE := $(GOOGLE_APPLE)
release-values: export GOOGLE_WEB := $(GOOGLE_WEB)
release-values: export GOOGLE_DESKTOP := $(GOOGLE_DESKTOP)
release-values:
	@sum=$$(.github/release/values.sh sum) && for name in SERVER GOOGLE_APPLE GOOGLE_WEB GOOGLE_DESKTOP; do printf %s "$$(printenv $$name)" | gh variable set $$name || exit 1; done && echo "$$sum" > .github/release/values.sha256

# The version of this commit, the same that release.yml gives all apps.
VERSION_HERE = $(shell .github/release/version.sh number | sed -n 's/^version=//p')
IOS_VERSION = $(VERSION_HERE)
testflight: test-store-check
	@apps/mac/Scripts/release-number.sh source "$(BRANCH)" >/dev/null
	@case "$(SERVER)" in https://*) ;; *) echo "Set SERVER to the real server first."; exit 1;; esac
	@test -n "$(GOOGLE_APPLE)" || { echo "Google's client id is missing: GOOGLE_APPLE in google.local.mk."; exit 1; }
	@test ! -e "$(STORE)" || { echo "There is one from this commit already, or one that broke off. Look at it and take it away first: $(STORE)"; exit 1; }
	cd apps/ios && xcodegen generate --quiet
	mkdir -p "$(STORE)"
	xcodebuild -project apps/ios/Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=iOS" -derivedDataPath $(CACHE)/ios-trial -allowProvisioningUpdates \
		-archivePath "$(STORE)/Tiptop.xcarchive" DEVELOPMENT_TEAM=28ZZZUC7C5 'TIPTOP_SERVER=$(subst //,/$$()/,$(SERVER))' TIPTOP_GOOGLE_CLIENT=$(GOOGLE_APPLE) TIPTOP_APPLE_SIGN_IN=YES MARKETING_VERSION=$(IOS_VERSION) -quiet archive
	plutil -create xml1 "$(STORE)/export.plist"
	plutil -insert method -string app-store-connect "$(STORE)/export.plist"
	plutil -insert destination -string export "$(STORE)/export.plist"
	plutil -insert teamID -string 28ZZZUC7C5 "$(STORE)/export.plist"
	xcodebuild -exportArchive -archivePath "$(STORE)/Tiptop.xcarchive" -exportOptionsPlist "$(STORE)/export.plist" -exportPath "$(STORE)/ready" -allowProvisioningUpdates
	@apps/ios/Scripts/check-store.sh "$(STORE)"/ready/*.ipa "$(SERVER)" "$(IOS_VERSION)"
	@echo "Nothing was sent. After the owner's yes: make testflight-upload"

# Sends what "make testflight" made from this commit to Apple, after the owner's yes to this one. It can't be taken back, only stopped.
# All in one line for the shell, so that "make -i" doesn't go on after a no. Apple gives it its build number. At first only people of the team can get it. Others get it only when somebody chooses that in App Store Connect.
testflight-upload:
	@test -d "$(STORE)/ready" || { echo "Run make testflight first, from this commit."; exit 1; }; \
	test ! -e "$(STORE)/sent" || { echo "This one was sent already."; exit 1; }; \
	apps/ios/Scripts/check-store.sh "$(STORE)"/ready/*.ipa "$(SERVER)" "$(IOS_VERSION)" || exit 1; \
	test -t 0 || { echo "Run this in a terminal: it asks first."; exit 1; }; \
	printf 'This sends version $(IOS_VERSION) to Apple. Type the version to go on: '; read answer; test "$$answer" = "$(IOS_VERSION)" || { echo "Nothing was sent."; exit 1; }; \
	cp "$(STORE)/export.plist" "$(STORE)/upload.plist" && plutil -replace destination -string upload "$(STORE)/upload.plist" && \
	xcodebuild -exportArchive -archivePath "$(STORE)/Tiptop.xcarchive" -exportOptionsPlist "$(STORE)/upload.plist" -exportPath "$(STORE)/sent" -allowProvisioningUpdates

test-store-check:
	@apps/ios/Tests/check-store.sh

# The same for Android phones and tablets: dist/Tiptop-android-trial.apk, installed with "adb install -r".
android-trial:
	cd apps/android && ./gradlew :app:assembleDebug -Ptiptop.server=$(SERVER) -Ptiptop.google.client=$(GOOGLE_WEB) $(FIREBASE)
	mkdir -p dist && cp $(CACHE)/android/app/outputs/apk/debug/app-debug.apk dist/Tiptop-android-trial.apk

# Whether the four FIREBASE_ values can be right. Without them nobody would get notifications, and nothing would say so.
android-values: export FIREBASE_APP := $(FIREBASE_APP)
android-values: export FIREBASE_KEY := $(FIREBASE_KEY)
android-values: export FIREBASE_PROJECT := $(FIREBASE_PROJECT)
android-values: export FIREBASE_NUMBER := $(FIREBASE_NUMBER)
android-values:
	@apps/android/check-firebase.sh

# The Android copy for people, not signed yet: dist/Tiptop-android-unsigned.apk, and the same as a bundle for Google Play (.aab). Holds no demo. Needs SERVER, GOOGLE_WEB and the four FIREBASE_ values.
# Only from main exactly as it is at GitHub, so that everyone can see what they got. The build number counts the commits, because Android never takes a lower one.
android-release: android-values
	@test -z "$$(git status --porcelain)" || { echo "There are changes that aren't committed. A release is made only from main as it is at GitHub."; exit 1; }
	@git fetch -q origin main && test "$$(git rev-parse HEAD)" = "$$(git rev-parse FETCH_HEAD)" || { echo "This isn't main as it is at GitHub. A release is made only from that."; exit 1; }
	@test "$$(git rev-parse --is-shallow-repository)" = false || { echo "The build number counts every commit, and this copy doesn't have them all."; exit 1; }
	@case "$(SERVER)" in https://*) ;; *) echo "Set SERVER to the real server first."; exit 1;; esac
	@test -n "$(GOOGLE_WEB)" || { echo "Set GOOGLE_WEB in google.local.mk first, or nobody can sign in."; exit 1; }
	@cd apps/android && ./gradlew :app:assembleRelease :app:bundleRelease -Ptiptop.server=$(SERVER) -Ptiptop.google.client=$(GOOGLE_WEB) $(FIREBASE) -Ptiptop.apple=$(ANDROID_APPLE) -Ptiptop.build=$$(git rev-list --count HEAD) -Ptiptop.version=$(VERSION_HERE)
	mkdir -p dist && cp $(CACHE)/android/app/outputs/apk/release/app-release-unsigned.apk dist/Tiptop-android-unsigned.apk
	cp $(CACHE)/android/app/outputs/bundle/release/app-release.aab dist/Tiptop-android-unsigned.aab

# By the owner: signs that copy as dist/Tiptop-android.apk. Asks for the password itself, and stops when it isn't our key or a debug build.
# The fingerprint is no secret: every copy carries it.
ANDROID_KEY := FE:6D:7A:AA:FF:DD:2C:6A:AE:F5:AC:28:00:A2:6A:02:A6:8F:F9:7C:DE:32:FE:98:A5:62:5D:D9:52:BB:8B:07
android-sign:
	@apps/android/sign.sh "$(KEY)" dist/Tiptop-android-unsigned.apk dist/Tiptop-android.apk "$(ANDROID_KEY)"

# By the owner: the same for the bundle, dist/Tiptop-android.aab. Google Play puts its own signature on what people get; ours only says that it is from us.
android-sign-bundle:
	@apps/android/sign-bundle.sh "$(KEY)" dist/Tiptop-android-unsigned.aab dist/Tiptop-android.aab "$(ANDROID_KEY)"

install: mac
	mkdir -p $(HOME)/Applications && rm -rf "$(HOME)/Applications/Tiptop Remote.app" && ditto "$(APP)" "$(HOME)/Applications/Tiptop Remote.app"
