# Where our own server runs

`https://api.tiptop.biskremer.com`, on a machine it shares with other projects. Everything of ours is in `/opt/tiptop`, one container, one Docker volume (`tiptop_data`), one nginx file and two timers. Nothing here touches the others.

**Updates.** After every test on `main` passes, GitHub publishes the image it tested, if the server's code changed, and signs that this repository's `ci.yml` made it from `main`. The machine looks every five minutes. It takes an image only with that signature (`tiptop-verify`) and only from a run at least as new as the last one it installed, backs up the database, and switches. If the new version doesn't answer within 30 seconds it goes back to the last one, and never tries that one again. If the signature can't be checked, for whatever reason, the version that runs stays. In all these cases GitHub sees that the new build isn't running, its `deployed` check fails, and it emails the owner. The check says why. Now and then one of GitHub's machines gets no connection while others do: then run the job again. GitHub has no way into the machine.

**Now and then the same code comes as a new image.** `publish` in `ci.yml` leaves the image alone when the server's code didn't change, but only if it can prove that the image from before is ours. If that check fails once, for example because the network does, it publishes the same code again under the same build number. The machine then switches as for any update: a copy of the database, and a restart of a few seconds. `/v1/health` shows no difference.

Going back changes the program, not the database: apps may have written to it since. So it only helps while both versions can read the same database. See "When an update changed the database".

**Backups.** Every night at 03:40 into `/opt/tiptop/backups`, and one before each update. None gets older than two weeks: we promise that to people who delete their account. A container that runs only for this makes the copy, so it also works while the server crashes, and the server can't reach any copy. Root checks each one before keeping it. If no copy can be made before an update, for example because the database is damaged, its files are kept as they are, in `before-update-as-is`, and the update goes on. All of it is on the same disk, so it doesn't help if the machine is lost, and nobody is told when a night's copy fails.

**Limits.** 512 MB of memory, one processor. The relay passes on at most 100 GB a day for everyone and 25 GB for one person, and 20 megabits per second each way for one account. An account has at most four relays at once, everyone together 300. Until the public launch, `server.env` says that nobody new gets an account.

**Internet addresses.** nginx writes no access log and no error log for our address, because both would keep the internet addresses of callers: if it answers with an error, look at `docker logs tiptop-server`.

## By hand, as root on the machine

| | |
|---|---|
| How is it? | `curl -s https://api.tiptop.biskremer.com/v1/health; docker logs --tail 50 tiptop-server` |
| Update now | `systemctl start tiptop-update` |
| Stop updating | `systemctl disable --now tiptop-update.timer` |
| Why no update? | `journalctl -u tiptop-update -n 30` |
| Go back to the version before | `/opt/tiptop/tiptop-update tiptop-server:previous`. It stays until `main` has a new build. A version that didn't work never counts as the one before |
| Back up now | `/opt/tiptop/tiptop-backup by-hand` |
| Did the backups work? | `systemctl status tiptop-backup; ls -l /opt/tiptop/backups` |
| Put a copy back | `/opt/tiptop/tiptop-restore tiptop-2026-12-24`, a name from `backups`. See below |
| Change a setting | edit `server.env`, then `cd /opt/tiptop && IMAGE=tiptop-server:current docker compose up -d --pull never`. Right after, `curl https://api.tiptop.biskremer.com/v1/health`. No answer: `docker logs tiptop-server` says why. Unlike an update, this doesn't go back by itself, so take the line out and apply again |

## Count for the dashboard

`tiptop-count` writes three small files, and each run replaces the one before. Nothing about anybody is in them. Only accounts with a list of devices count, and only devices on it.

- **`totals/night.json`,** at 04:10 from the night's copy: all accounts, the new ones since the night before, and the accounts and devices (by kind) that were online in the 24 hours and in the 30 days before the copy.
- **`totals/now.json`,** at 09, 13, 17 and 21 o'clock, from a copy of its own that is deleted at once: all accounts, the new ones since the night, and what was online since midnight. A run at midnight clears it away.
- **`totals/week.json`,** once a week, in the run at 04:10. Two groups: who joined 7 to 13 days ago, and who joined 30 to 36 days ago, by the first entry of their device list. For each: how many have a computer and a second device, how many had a device online in the last 7 days, and how many a phone or tablet. A group has at least five people, else up to four weeks are taken together, else it is `null`. 1 to 4 who got there are "a few", 1 to 4 who didn't "all but a few", both at once "some". People who deleted their account are missing.

The numbers of the night and of today are exact. While few people use Tiptop, a number by kind of device can be about one person, so those aren't kept: the dashboard reads them from the file each time and writes down only "under 5" for anything below five. There is no sum of all devices. What can't be known is `null`, never 0. When a count fails, the file from before stays and says itself how old it is.

**The privacy page comes first.** It says all this. No copy counts that was made before the script was put here, so put it here only when the page is online.

`install.sh` doesn't install it. By hand, after the owner's yes: `install -m 755 tiptop-count /opt/tiptop/ && install -m 644 tiptop-count{,-today}.{service,timer} /etc/systemd/system/ && systemctl daemon-reload`, then `systemctl enable --now tiptop-count.timer tiptop-count-today.timer`. To see it at once: `/opt/tiptop/tiptop-backup && systemctl start tiptop-count` and look at `/opt/tiptop/totals/night.json`. To take it off: `systemctl disable --now tiptop-count.timer tiptop-count-today.timer` and delete these five files and `totals`.

## The weekly note

People who said yes to it send one note a week: [`NOTE.md`](../../packages/protocol/NOTE.md). The server adds each to sums and drops it. The entrance is closed unless `server.env` says otherwise.

- **The running week** is in the volume, as `tiptop.note.json`, written after every fifth note. No copy has it: `tiptop-backup` copies only the database, and `tiptop-restore` and `tiptop-update` leave it out.
- **Finished weeks**, the last four, are in `tiptop.note-weeks.json`, with groups of kinds of device that each have ten notes or more, or none.
- **`tiptop-notes`** looks every night at 04:25. It trusts nothing in that file: a small plain file, exactly the form, no week that still takes notes, at least five notes, and ten in each group. Each week becomes `totals/note-<Monday>.json` once, and goes after 400 days. `doubt` is `true` when a group sent more notes than its kinds had devices online in the last 30 days, by the night's count, and `null` when that isn't known. If anything is wrong, nothing is taken and `systemctl status tiptop-notes` says why.

**Turn it on,** after the owner's yes, in this order:

1. The privacy page with its part about this is online.
2. `/v1/health` shows a server that knows it.
3. The new files of this folder are there, as in "New files on a machine that already runs". Before that a copy could hold the running week.
4. `install -m 755 tiptop-notes /opt/tiptop/ && install -m 644 tiptop-notes.{service,timer} /etc/systemd/system/ && systemctl daemon-reload && systemctl enable --now tiptop-notes.timer`.
5. `TIPTOP_WEEKLY_NOTE=1` into `server.env`, then "Change a setting". `curl -s -d '{}' https://api.tiptop.biskremer.com/v1/note` says `malformed` and no longer `notFound`.

**Turn it off:** take the line out and apply. The apps don't notice, and the sums of the running week are deleted. To take the night job off too: `systemctl disable --now tiptop-notes.timer`, and delete its three files and `totals/note-*.json`. If it stays off for good, also delete `tiptop.note*` in the volume: the finished weeks there would stay longer than the 400 days that we promise.

## Turn on Apple's sign-in in a browser

The machine updates only the server, never nginx or `server.env`, so this is done by hand once, in this order:

1. At Apple: a Services ID, grouped with the app's identifier, with our domain and `https://api.tiptop.biskremer.com/v1/apple/return` as its return URL.
2. A server that knows it is running: `main` has it, and `/v1/health` shows its build.
3. In `server.env`: `TIPTOP_APPLE_SERVICES_ID=com.biskremer.tiptop.web`. Not in `TIPTOP_APPLE_CLIENT_IDS`. Then "Change a setting" above.
4. Look: `https://api.tiptop.biskremer.com/v1/apple/app` answers 200. Before, it was 404.

For Android, before the app is installed anywhere, because Android looks at the link when it installs:

1. In nginx: the line with `assetlinks.json` from `nginx.conf` here, then `nginx -t`, then reload.
2. In `server.env`: `TIPTOP_ANDROID_FINGERPRINTS=` with the SHA-256 fingerprint of the certificate that signs the app, `AB:CD:…`, as `keytool` prints it. For Google Play that is Google's app signing certificate, shown in the Play Console, not our upload key. An app file we hand out ourselves has our own. If there are both, both go in, with a comma between. Then "Change a setting".
3. Look: `https://api.tiptop.biskremer.com/.well-known/assetlinks.json` answers 200 and shows that fingerprint.

To turn it off, take the line with `TIPTOP_APPLE_SERVICES_ID` out of `server.env` and apply it.

## Turn a Google client off

The Apple apps, Android and Windows each have one client at Google. All copies of the Windows app share theirs: **turning it off stops Google sign-in in every one of them** until an update brings a new client. To turn one off, both are needed: delete the client at Google, under "Clients", and take its id out of `TIPTOP_GOOGLE_CLIENT_IDS` in `server.env` here and on the machine, then "Change a setting". Everybody who signs in with Google in that app needs a new version with another client. Devices that are on an account already stay on it.

## The key for addresses

With `TIPTOP_ADDRESS_KEY` in `server.env`, Apple and Google open the same account for the same Gmail address. The key is only on the machine and in the owner's password manager: never here, in a backup, in a log or in a message. It stays there, whether new accounts are open or closed.

**Set it,** once the version that knows it runs well without it:

1. `grep -c '^TIPTOP_ADDRESS_KEY=' /opt/tiptop/server.env` says 0. If there is a key already, stop: another one would be refused. Whoever has an account by each way by now keeps two.
2. `printf '\nTIPTOP_ADDRESS_KEY=%s\n' "$(openssl rand -base64 32)" >> /opt/tiptop/server.env`. This shows nothing. `stat -c '%U %a' /opt/tiptop/server.env` still says `root 600`.
3. Show it once in your own terminal and put it into the password manager, all 44 characters after the first `=`, with the `=` at the end: `grep '^TIPTOP_ADDRESS_KEY=' /opt/tiptop/server.env`. Never in a terminal that is recorded, and close that window afterwards.
4. Apply it, as in "Change a setting". `docker logs --tail 20 tiptop-server` says `Apple and Google open the same account for the same address`.

**Turn it off:** take the line out and apply. Nothing is matched any more, and the log says so. Sign-ins that were joined stay joined. The fingerprints stay in the database too, so that the same key goes on where it stopped. To clear them as well, do it like a change of the key, only without a new one.

**Change it,** when it was lost or somebody saw it. In this order:

1. Put the new key in place of the old one in `server.env`, and into the password manager.
2. In one line, so that nothing starts with the old key in between: `cd /opt/tiptop && docker exec tiptop-server /tiptop-server --forget-addresses && IMAGE=tiptop-server:current docker compose up -d --pull never`. This clears all fingerprints. Joined sign-ins stay, and an address is noted again when its account adds a device.
3. The log says the same as in step 4 above. If it says that this isn't the key the database was used with, the server started with the old one in between. It has the new one by now, so: `docker exec tiptop-server /tiptop-server --forget-addresses && docker restart tiptop-server`.

**Copies from before a change** hold the fingerprints of the old key. Whoever has such a copy and the old key can still try addresses, until the copy is deleted: after two weeks at most. After putting one back, the log says that this isn't the key the database was used with, and nothing is matched. Then the same line helps: `docker exec tiptop-server /tiptop-server --forget-addresses && docker restart tiptop-server`. Sign-ins joined since any copy are gone with it, and wait for a yes again.

## The key for notifications

With a key from Apple, the owner's iPhone and Mac ring when a new device asks to be added. Only the server's settings hold it, and the owner's password manager: never git, the database, a backup, a log or a message. Apple lets you download it once.

1. At Apple, by the owner: Push Notifications turned on for `com.biskremer.tiptop`, and a key for Apple Push Notifications that is **topic-specific**, only for that identifier, and only for production. A key for the whole team could write in the name of every app of it.
2. On the machine, with the file from Apple in a folder that only root can read. This shows nothing:

   ```bash
   printf '\nTIPTOP_PUSH_TEAM_ID=%s\nTIPTOP_PUSH_KEY_ID=%s\nTIPTOP_PUSH_KEY=%s\n' <team id> <key id> "$(grep -v -- ----- <file>.p8 | tr -d '\r\n')" >> /opt/tiptop/server.env
   ```

   The team's id is there only once, also with a second key for the sandbox (`TIPTOP_PUSH_SANDBOX_KEY_ID`, `TIPTOP_PUSH_SANDBOX_KEY`).
3. "Change a setting" above. `docker logs --since 5m tiptop-server 2>&1 | grep -e notified -e TIPTOP_PUSH` finds nothing. A line there means that the key can't be read. No line only means that it can: a wrong id, a revoked key or a closed port shows at the first notification.
4. The server calls `api.push.apple.com` on port 443, so the machine must let that out.
5. Try it. The owner's iPhone has the app and allowed notifications. Let a new device sign in and ask to be added: the iPhone rings, and `docker logs --since 5m tiptop-server 2>&1 | grep notified` shows `notified` with `sent=1` or more, and no `not notified`. Then delete the file from Apple.

**Stolen or seen by somebody:** revoke it at Apple, make a new one, put it in place of the old one and apply. **To turn it off,** take the lines out and apply.

### For Android

With a key from Google, Android phones ring too. The same rules hold for it. Without it all else works. It goes in only once people have the Android app that shows its own words instead of those that come, see `THREATS.md`.

1. At Google, by the owner: a Firebase project only for this, without Analytics, and not the one for "Sign in with Google". In it a role of our own with the one right `cloudmessaging.messages.create`, a service account with only that role, and a key for that account as JSON. **Not** the key that Firebase offers under "Generate new private key": it can do much more. If Google refuses to make a key, or the small role isn't enough, stop and ask.
2. On the machine, with the file from Google in a folder that only root can read. This shows nothing:

   ```bash
   from() { sed -n "s/.*\"$1\": \"\([^\"]*\)\".*/\1/p" <file>.json; }
   printf '\nTIPTOP_GOOGLE_PUSH_PROJECT=%s\nTIPTOP_GOOGLE_PUSH_ACCOUNT=%s\nTIPTOP_GOOGLE_PUSH_KEY_ID=%s\nTIPTOP_GOOGLE_PUSH_KEY=%s\n' "$(from project_id)" "$(from client_email)" "$(from private_key_id)" "$(from private_key | sed 's/-----[A-Z ]*-----//g; s/\\n//g; s/\\u003d/=/g')" >> /opt/tiptop/server.env
   ```
3. "Change a setting" above. `docker logs --since 5m tiptop-server 2>&1 | grep TIPTOP_GOOGLE_PUSH` finds nothing.
4. The server calls `oauth2.googleapis.com` and `fcm.googleapis.com` on port 443, so the machine must let that out.
5. Try it as with Apple. `403` in a line with `not notified` means that the role isn't enough. Then delete the file from Google.

**Stolen or seen by somebody:** delete it at Google, under the account's keys. Then as above.

## Put a copy back

`tiptop-restore <copy>` stops the server, keeps what is there now as `backups/set-aside-<time>`, puts the copy in place, starts the server and waits until it answers. A copy that is damaged or not our database is refused before anything is stopped. If the server doesn't work with the copy, it says so and names what was set aside. If it is cut off halfway, no update starts anything until it has been run again. Then:

1. An app that is signed in still shows its computers.
2. What apps did since that copy is gone, and accounts deleted since then are back. A device added since then has to sign in and be added again. A device that has seen a longer list of its account than the copy holds keeps that one and can't change it any more, because a cheating server would look the same to it. For that person only deleting the account and starting again surely helps. With `TIPTOP_NO_NEW_ACCOUNTS=1` they, and everyone whose account is newer than the copy, count as new and are refused. To let them in, see below. Take the newest copy that works, and there are fewest of them.
3. If it was the wrong copy: `tiptop-restore set-aside-<time>`.

**To let them in,** in this order, because meanwhile anybody can start an account. "Apply" is "Change a setting" above:

1. Take `TIPTOP_NO_NEW_ACCOUNTS=1` out of `server.env`, and nothing else. Apply. They sign in.
2. Put `TIPTOP_NO_NEW_ACCOUNTS=1` back and apply. `docker logs tiptop-server 2>&1 | grep 'no new accounts'` finds a line.

## When an update changed the database

The server changes its database when it starts (`STEPS` in `server/src/store.rs`), and an older version refuses to open a newer database. So after such an update, going back needs the old program and the old database together, and loses what apps did in between. The rule:

1. A change to the database goes out alone, in a pull request that does nothing else.
2. Before merging, the new version is started on a copy of a real backup, and an app signs in to it.
3. If it can be done in two steps, it is: first a version that can read both, and once that runs well, the one that changes the database.
4. If the new version didn't answer, the machine is back at the old program by itself, and only the database is missing: `tiptop-restore before-update`, without an image. If it was installed and goes wrong within minutes: `tiptop-restore before-update tiptop-server:previous`. Do that before any other update, also one by hand: each writes `before-update` anew. After that the last night's copy is the one to take. The machine doesn't install the bad one again, because `main` still is the build it has already tried. The next build has the cure.
5. If it goes wrong later, better repair it with a new version than go back.

## The verifier

`tiptop-verify` runs cosign, from an image that `verifier.Dockerfile` names by its exact content. Dependabot proposes newer ones as a pull request, and `ci.yml` tries them on a real signature. The machine never changes its own verifier or any other file of this folder: for that someone runs `./install.sh` there, without an image, after reading what changed. An old verifier goes on working until Sigstore changes something fundamental. Then updates stop, visibly, and the server goes on.

## New files on a machine that already runs

The machine updates only the server, never the files of this folder. When they change:

1. `systemctl stop tiptop-update.timer tiptop-backup.timer`, and wait until `systemctl is-active tiptop-update tiptop-backup` says `inactive` twice.
2. Copy this folder from `main` to the machine and run `./install.sh` in it, without an image. The server goes on meanwhile.
3. Compare `/opt/tiptop/server.env` with the one here, because `install.sh` never changes it. Until the public launch it needs the line `TIPTOP_NO_NEW_ACCOUNTS=1`. Make sure first that your own account exists. `TIPTOP_ADDRESS_KEY` is only there and in the owner's password manager. See "The key for addresses".
4. `cd /opt/tiptop && IMAGE=tiptop-server:current docker compose up -d --pull never` makes the container again, with a few seconds' break. `docker logs tiptop-server 2>&1 | grep 'no new accounts'` finds a line.
5. `systemctl start tiptop-update`. After the first time, `/opt/tiptop/seen` is there. Without that file the machine doesn't know yet which build it has looked at, and the timer would undo going back by hand.
6. `systemctl start tiptop-update.timer tiptop-backup.timer`.

## Set it up again

1. DNS: an `A` record for `api.tiptop.biskremer.com`, not proxied. A proxy in front would see less of the caller and slow the screen.
2. Look over `server.env`: with `TIPTOP_NO_NEW_ACCOUNTS=1` an empty server lets nobody in. `./install.sh <image>` copies the files of this folder and starts the server. `<image>` is one that `./tiptop-verify` accepted, fetched with `docker pull` by the digest it printed: `install.sh` itself checks nothing. It never changes a `server.env` that is there already. Then `systemctl start tiptop-update`, so that it knows what `main` is, and `systemctl enable --now tiptop-backup.timer tiptop-update.timer`.
3. The certificate: `certbot certonly --webroot -w /opt/tiptop/web -d api.tiptop.biskremer.com --deploy-hook "systemctl reload nginx"`. nginx needs the first half of `nginx.conf` for that; the second half comes after.
