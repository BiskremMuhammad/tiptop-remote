# Versioning

**One release, one name, on every platform.** The identical version ships on Mac, Windows, Linux, iPhone and Android. If the name differs anywhere, the release is not done.

## How we ship

A merge to `main` ships no app. A version ships when a pull request puts it on top of `WHATS_NEW.md`, and that happens only on the owner's word: "now update the version and ship". **The server is different:** a merge that changes it goes live by itself, so such a merge needs the owner's yes before it.

1. **One small pull request with only `WHATS_NEW.md`.** With any other file in it, nothing ships. The version's name is today's date in UTC (`date -u`). Touch no `project.yml`: the build stamps the version itself.

   ```
   # What's new

   ## 1.27.0105

   ### New
   - See all screens of a computer at once

   ### Improved
   - Pictures come faster on a slow network

   ### Fixed
   - Sound works again after sleep
   ```

   For people, not for us: short, simple, nothing technical. The groups in this order, and only those that have something. Points of at most 90 letters, 500 letters in all, because Google Play takes no more. Older versions stay below. The pull request's job `look` checks all this, so merge only when it is green too. It tests nothing that `main` names as green with the same files within a day, and everything else, so it takes two minutes or up to twenty. Bring it up to date with `main` before: if `main` has something newer, that is tested after the merge.
2. **Merge it the same day, and nothing else until "Release" is through**, about a quarter of an hour, or longer when GitHub has no Mac free. Another merge would stop its tests.
3. **The Mac** goes by itself from there: the owner's Mac first, everybody later.
4. **iPhone and Android** go to the testers by themselves too, from the same run and with this text: to TestFlight's internal group and Google Play's internal test. Nobody has to press anything. The run's page says at its end where everything went. When one wasn't sent, its job says why, and "Re-run failed jobs" tries again without sending anything twice, for 14 days. While Google still looks at a public version, it takes nothing else: start that job again when it is through, or leave it to the next version. **The public versions** in the App Store and on Google Play stay by hand, and only on the owner's word. **As long as the owner's setup for one of them isn't done,** the page says so, and it goes by hand from exactly that commit: `make testflight`, `make android-release`, with the text of `.github/release/whats_new.py text`. **Windows** goes to the Microsoft Store by hand.
5. **When everybody can have the Mac version:** `.github/release/on-github.sh` shows the text for GitHub's page of releases, and `on-github.sh publish` puts it there. It goes by the public list, so it can't be too early.

- **A run failed or was stopped:** open it. Its last page says which apps went out and which didn't. Was it only GitHub, such as no free Mac, press "Re-run failed jobs". It stays the same version, and needs no new pull request. If a newer merge stopped the tests, do that first in CI or Windows of the same commit.
- **To stop a run that waits for a Mac:** `gh api -X POST repos/BiskremMuhammad/tiptop-remote/actions/runs/<id>/force-cancel`. A plain cancel only ends one try, and the next one starts.
- **Another app doesn't build:** the Mac goes to its testers without waiting for the others. iPhone, Android and Windows leave only together, so then none of them does. Repair it and ship a new entry with the same name and `(2)`, or `(3)`: it gets a higher number, in all four. Everybody gets a Mac version only when the owner releases it.
- **A second one on the same day:** `## 1.27.0105 (2)` on top. People see the same name.
- **After a stopped version:** ship a new entry, on the same day with `(2)`.
- **Leave the file alone otherwise.** A corrected text ships nothing: the run stops before it builds. But that run is then the newest one, and a version that isn't signed yet would be passed over. Correct the text in the stores and on GitHub's page instead.
- **A try without shipping:** start "Release" by hand under Actions. It builds without waiting for tests, and gets no proof, so nothing of it can be signed or sent.

## Shape: `MAJOR.YY.MMDD`

A date version, stamped with the day the release is cut.

| Part | What it is | Example (2026-12-23) |
|---|---|---|
| `MAJOR` | The marketing version. `0` until the first public release, `1` since then (29 December 2026). Moves only on the owner's explicit word | `1` |
| `YY` | Two-digit year | `26` |
| `MMDD` | Month and day, always four digits, so January to September have a zero in front | `1223` |

So 2026-12-29 is `1.26.1229`, and 2027-01-05 is `1.27.0105`.

Three parts, because Apple rejects a fourth. Each new date compares higher than the last, which the stores require. They and Windows compare the parts as numbers, so `0105` and `105` are the same day to them. **People and our own files always get the four digits.** Nothing of ours compares names to find out what is newer: that is what the build number is for.

## Rules

- **A new version means the day it ships.** `.github/release/version.sh` takes it from the commit. `make version` is only for a Mac release made by hand.
- **There is no hotfix number.** A hotfix is a new release with its own date.
- **Two releases on one day keep the same name.** Only the build number goes up, and `WHATS_NEW.md` calls the second one `(2)`.
- **Never reuse or rewind a name** once a copy carrying it has reached anyone, testers included. Always go forwards.

## Where the number lives

One place per app, never duplicated. Every target of an app takes it from there.

| App | File | Field |
|---|---|---|
| Mac, iPhone and iPad | `apps/mac/project.yml`, `apps/ios/project.yml` | `MARKETING_VERSION`. A release stamps its own copy with the day of the commit, so what stands here may be older |
| Android, Windows, Linux | added with each app | must equal the Mac one |

## Build numbers

A separate count for each store. They never need to match across platforms.

- **iPhone and iPad:** `CURRENT_PROJECT_VERSION` stays `1`. A release takes the number of commits, as on the Mac. For `make testflight` App Store Connect assigns one on upload.
- **Mac:** `make release` counts the commits, so every release from `main` has a higher number, also the second one of a day. In `project.yml` it stays `1`. Updates go by this number, so with the update key in it a release takes no number from anywhere else.
- **From a branch `release/…`** (`make release BRANCH=release/…`): merge it into `main` afterwards, before the next release and never squashed. Otherwise `main` could reach the same number with other code, and a Mac would never take that one. Such a branch has a pull request with green checks before a release is made from it.
- **Android:** `make android-release` counts the commits and makes that the `versionCode`. Only from `main`, never by hand. Android takes no lower one, and Play takes each only once, so a second upload needs a new commit.
- **Windows:** a release takes the number of commits, as on the Mac. The app and the installer go by it, and neither ever goes back to a lower one. In a package, the Store keeps the fourth part for itself, and the number of commits has to be in it. So `package.ps1` makes `YY.MMDD.<commits>.0` out of the same version, without a zero in front, which the Store doesn't take: `27.105.1800.0` for `1.27.0105`. In the same way Windows keeps the numbers of a file as `1.27.105.1800`. The app itself, the installer and the list always say `1.27.0105`.

## Tags

Tag every store submission as `<platform>/v<version>+<build>`. Where the build number isn't known yet, use the first 8 characters of the commit. Never for the Mac: `make feed` counts only tags that end in a build number.

```
mac/v1.26.1229+1050    android/v1.27.0105+12
```

The release jobs will create the tags. Nobody does it by hand. The Mac's comes with `on-github.sh publish`.

## What changes together

Four things need a second change in the same pull request: Rust in `rust-toolchain.toml` takes the server's image in `server/Dockerfile` and the pages in `licences/` along, .NET in `global.json` takes `licences/windows.txt` along, WinUI in `apps/windows/Tiptop.csproj` takes the WebView2 line below it and `licences/windows.txt` along, and a library in `apps/android/gradle/libs.versions.toml` takes `licences/android.txt` along, which `make licences` writes. For `licences/windows.txt`, take the file from the artifact "licences" of the Windows run that fails.

## Updates of the Mac app

The app looks about once an hour at `https://updates.tiptop.biskremer.com/mac.xml`, and also when it starts, when the Mac wakes and when it comes to the front, but by itself never twice in ten minutes. It updates itself, with [Sparkle](https://sparkle-project.org). It takes a version only if the list and the file are both signed with our update key, and never an older one. It goes in when nobody has touched that Mac for ten minutes and no computer is open in either direction, or when the app is quit. With "Update automatically" off, it only says on the Help page that there is one. While a computer is open in either direction it looks all the same and says that there is one, but loads nothing and puts nothing in before the connection ends. The dot on Help shows from the moment one is found until it is in. `Updates.swift` has the states, and `TIPTOP_UPDATE=ready make demo` shows one.

- **The key** is made once by the owner with `make update-key`. Its private half exists only in the owner's password manager: never in the login keychain, where other programs of the same user could get at it, and never in a file, the repo or a chat. Its public half goes into `apps/mac/Config/App.xcconfig`. Without it no copy updates itself. **If it is lost, nobody gets updates any more**, and everyone has to download the app again by hand. That is on purpose: nothing else can take its place.
- **Signed by us:** before a new version is unpacked for good, the app itself checks its size, its signature with the update key, and that it is Tiptop signed by our team at Apple (`UpdateCheck.swift`). So the team, the identifier and the name of the app in the zip can never change for a copy people already have.
- **A release:** `make release`, try it, then `make feed`. It asks for the key: copy it from the password manager and paste it there. First the zip goes to a GitHub release with the tag it names, then the list. The other way round, apps would look for a file that isn't there. Copies up to build 1303 ask `https://tiptop.biskremer.com/updates/mac.xml`. The website passes the same list on there by itself.
- **The website's download:** `/mac` leads by itself to the version in `mac.xml`: to the .dmg beside its zip, or to the zip if there is none. Before a .dmg goes there, add its line to `apps/mac/download.sha256` on `main` (`shasum -a 256 <the .dmg>`). Every hour `look.yml` checks what `/mac` gives out, and tells the owner when it is neither a .dmg with a line nor the zip that the signer itself put there. Old lines can go when no address leads there.
- **One that must not wait:** `make feed CRITICAL=<build>`. Every copy with a lower build number takes the new version as soon as nobody is connected in either direction, without the ten quiet minutes and also with "Update automatically" off. It never cuts a connection off. Usually it is the build of the release itself. Only the signed list can say this. The next lists must say it again, because a Mac that was off sees only the newest: `make feed` stops when the last list had such a number and none is given, and `CRITICAL=0` ends it. A copy that has an older version ready and waiting puts that one in first and finds the critical one when it starts again.
- **A few Macs first:** a Mac whose settings (`SUFeedURL`) name exactly `https://updates.tiptop.biskremer.com/early.xml` asks that list. It looks every five minutes or so, and puts a new version in after two quiet minutes instead of ten. A version that not everybody gets yet has `<sparkle:channel>first</sparkle:channel>` in the list, and every other Mac leaves it out. What must be signed is the same.
- **Testers:** somebody with our link, `com.biskremer.tiptop://test/<32 small hex letters>`, is asked once, and after a yes the app keeps that number as `TestVersions`. Before each look it loads `https://tiptop.biskremer.com/testers.json`, `{"testers": ["<SHA-256 of the number>"]}`. With its number in there it asks `early.xml`, as above. When the list is right and the number isn't in it, the app forgets the number. Without an answer, or with a broken list, it stays as it was. "Stop" on the Help page ends it too. `make test-testers`.
- **A bad release:** put the last `mac.xml` back at once, so nobody else gets it. Those who have it need a new release with a higher number, because an older one is refused.
- **It opens again after every update.** Sparkle's helper does that, but only if it sees the running app. If it doesn't, it puts the new version in at once and opens nothing. Then the app ends by itself, also when somebody is connected, because its files are gone, and leaves a small program behind (`OpenAgain.swift`) that opens the app at its own place if it is signed by us, and ends. Whoever quits Tiptop finds it closed.
- **Preparing has a limit** of five minutes, because Sparkle has none. Then the app ends Sparkle's helper, says that the update didn't work, and "Try again" begins from the start. If it was loading by itself, it tries that version again after a day, or when somebody presses.
- **After a change** to `Updates.swift`, `UpdateCheck.swift`, `OpenAgain.swift`, `UpdateMenu.swift`, the `SU…` lines in `project.yml` or Sparkle's version: `make test-updates`. A new Sparkle also changes `licences/licences.py` and `licences/texts/Sparkle.txt`.

## Updates of the Windows app

The copy from the website updates itself by the same rules as the Mac app. Its list is `https://updates.tiptop.biskremer.com/windows.txt`, at most 4 KB. The first line is the signature of every byte after it, made with the same update key:

```
<64 bytes of Ed25519 in base64>
tiptop windows update v1
version 1.27.0105
build 1800
size 98765432
sha256 <64 small hex letters>
date 2027-01-05T10:00:00Z
```

The order is fixed, and every line ends with one line feed. Later versions may add lines after `date`, which older apps don't read. The app makes the file's address itself: `Tiptop-Setup.exe` in the release `windows/v<version>+<build>` of `tiptop-updates`. So first the file goes out, then the list. Without a list nobody gets anything, and nothing breaks.

While a computer is open in either direction it looks and says that there is one, but loads nothing. By itself it puts in only what was the newest within the last hour, so a version that was taken back doesn't go in when a PC wakes up after days.

The website's `/windows` leads to such a file. Every hour `windows-look.yml` asks GitHub whether our workflow built it, and compares it with the list. A file without a list is a mistake too.

## The wire protocol

Devices update at different times, so an old app must keep working with a new one. After the first public release, **never break the protocol for an app people already have**: only add fields, never remove one or give it a new meaning. A change that can't follow this needs a new protocol version, supported next to the old one.

Security fixes are the exception: if an old version is unsafe, refuse it and tell the person to update.

Stored data follows *expand, migrate, contract*: add the new shape, move to it, and remove the old one at least one release later.

Keys are the exception, because the old copy is what has to go. Once a Mac's keys are in the keychain, the versions that kept them in files no longer start there. They stop instead of making a new key, so nothing is lost.
