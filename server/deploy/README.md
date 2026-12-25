# Where our own server runs

`https://api.tiptop.biskremer.com`, on a machine it shares with other projects. Everything of ours is in `/opt/tiptop`, one container, one Docker volume (`tiptop_data`), one nginx file and two timers. Nothing here touches the others.

**Updates.** After every test on `main` passes, GitHub publishes the image it tested, if the server's code changed, and signs that this repository's `ci.yml` made it from `main`. The machine looks every five minutes. It takes an image only with that signature (`tiptop-verify`) and only from a run at least as new as the last one it installed, backs up the database, and switches. If the new version doesn't answer within 30 seconds it goes back to the last one, and never tries that one again. If the signature can't be checked, for whatever reason, the version that runs stays. In all these cases GitHub sees that the new build isn't running, its `deployed` check fails, and it emails the owner. GitHub has no way into the machine.

Going back changes the program, not the database: apps may have written to it since. So it only helps while both versions can read the same database. See "When an update changed the database".

**Backups.** Every night at 03:40 into `/opt/tiptop/backups`, and one before each update. None gets older than two weeks: we promise that to people who delete their account. A container that runs only for this makes the copy, so it also works while the server crashes, and the server can't reach any copy. Root checks each one before keeping it. If no copy can be made before an update, for example because the database is damaged, its files are kept as they are, in `before-update-as-is`, and the update goes on. All of it is on the same disk, so it doesn't help if the machine is lost, and nobody is told when a night's copy fails.

**Limits.** 512 MB of memory, one processor. The relay passes on at most 100 GB a day for everyone and 25 GB for one person, and 20 megabits per second each way for one account. An account has at most four relays at once, everyone together 300. Until the public launch, `server.env` says that nobody new gets an account.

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

## Put a copy back

`tiptop-restore <copy>` stops the server, keeps what is there now as `backups/set-aside-<time>`, puts the copy in place, starts the server and waits until it answers. A copy that is damaged or not our database is refused before anything is stopped. If the server doesn't work with the copy, it says so and names what was set aside. If it is cut off halfway, no update starts anything until it has been run again. Then:

1. An app that is signed in still shows its computers.
2. What apps did since that copy is gone, and accounts deleted since then are back. A device added since then has to sign in and be added again. A device that has seen a longer list of its account than the copy holds keeps that one and can't change it any more, because a cheating server would look the same to it. For that person only deleting the account and starting again surely helps. With `TIPTOP_NO_NEW_ACCOUNTS=1` they, and everyone whose account is newer than the copy, count as new and are refused. So first take that line out of `server.env` and apply it (see "Change a setting"), and put it back when they have signed in. Take the newest copy that works, and there are fewest of them.
3. If it was the wrong copy: `tiptop-restore set-aside-<time>`.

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
3. Compare `/opt/tiptop/server.env` with the one here, because `install.sh` never changes it. Until the public launch it needs the line `TIPTOP_NO_NEW_ACCOUNTS=1`. Make sure first that your own account exists. `TIPTOP_ADDRESS_KEY` (see the server's README) is only on the machine and in the owner's password manager: never here, in a backup or in a message.
4. `cd /opt/tiptop && IMAGE=tiptop-server:current docker compose up -d --pull never` makes the container again, with a few seconds' break. `docker logs tiptop-server 2>&1 | grep 'no new accounts'` finds a line.
5. `systemctl start tiptop-update`. After the first time, `/opt/tiptop/seen` is there. Without that file the machine doesn't know yet which build it has looked at, and the timer would undo going back by hand.
6. `systemctl start tiptop-update.timer tiptop-backup.timer`.

## Set it up again

1. DNS: an `A` record for `api.tiptop.biskremer.com`, not proxied. A proxy in front would see less of the caller and slow the screen.
2. Look over `server.env`: with `TIPTOP_NO_NEW_ACCOUNTS=1` an empty server lets nobody in. `./install.sh <image>` copies the files of this folder and starts the server. It never changes a `server.env` that is there already. Then `systemctl start tiptop-update`, so that it knows what `main` is, and `systemctl enable --now tiptop-backup.timer tiptop-update.timer`.
3. The certificate: `certbot certonly --webroot -w /opt/tiptop/web -d api.tiptop.biskremer.com --deploy-hook "systemctl reload nginx"`. nginx needs the first half of `nginx.conf` for that; the second half comes after.
