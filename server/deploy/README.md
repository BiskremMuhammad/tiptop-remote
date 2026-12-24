# Where our own server runs

`https://api.tiptop.biskremer.com`, on a machine it shares with other projects. Everything of ours is in `/opt/tiptop`, one container, one Docker volume (`tiptop_data`), one nginx file and two timers. Nothing here touches the others.

**Updates.** After every test on `main` passes, GitHub publishes the image it tested, if the server's code changed. The machine looks every five minutes, backs up the database, and switches. If the new version doesn't answer within 30 seconds it goes back to the last one, and never tries that one again. GitHub then sees that the new build isn't running, its `deployed` check fails, and it emails the owner. GitHub has no way into the machine.

**Backups.** Every night at 03:40 into `/opt/tiptop/backups`, and one before each update. None gets older than two weeks: we promise that to people who delete their account. A container that runs only for this makes the copy, so it also works while the server crashes, and the server can't reach any copy. Root checks each one before keeping it. All of it is on the same disk, so it doesn't help if the machine is lost, and nobody is told when a night's copy fails.

**Limits.** 512 MB of memory, one processor. The relay passes on at most 100 GB a day for everyone, 25 GB for one account, and 20 megabits per second each way.

## By hand, as root on the machine

| | |
|---|---|
| How is it? | `curl -s https://api.tiptop.biskremer.com/v1/health; docker logs --tail 50 tiptop-server` |
| Update now | `systemctl start tiptop-update` |
| Stop updating | `systemctl disable --now tiptop-update.timer` |
| Back up now | `/opt/tiptop/tiptop-backup by-hand` |
| Change a setting | edit `server.env`, then `cd /opt/tiptop && IMAGE=tiptop-server:current docker compose up -d --pull never` |

## Set it up again

1. DNS: an `A` record for `api.tiptop.biskremer.com`, not proxied. A proxy in front would see less of the caller and slow the screen.
2. `./install.sh <image>` copies the files of this folder and starts the server. Then `systemctl enable --now tiptop-backup.timer tiptop-update.timer`.
3. The certificate: `certbot certonly --webroot -w /opt/tiptop/web -d api.tiptop.biskremer.com --deploy-hook "systemctl reload nginx"`. nginx needs the first half of `nginx.conf` for that; the second half comes after.
