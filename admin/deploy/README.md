# Where the admin page runs

`https://admin.tiptop.biskremer.com`, on the same machine as Tiptop's server and apart from it: `/opt/tiptop-admin`, one container with its own network, one Docker volume (`tiptop_admin_data`), one nginx file and two timers. It touches neither the server nor the machine's other projects. **Not online yet.**

**The scripts are the server's.** `make.sh` copies them from `server/deploy` with the admin page's names, so there is one version to repair. Updates, the signature, backups, going back and what each message means are described in `server/deploy/README.md`. Read `tiptop-admin-` for `tiptop-`, `admin.env` for `server.env` and `/health` for `/v1/health`. What differs:

- The image is `ghcr.io/biskremmuhammad/tiptop-admin`, and only `admin.yml` on `main` may have made it.
- 128 MB of memory, a quarter of a processor. Backups every night at 03:50.
- The data and its copies hold the authenticators' secrets. They belong to root and the program's user alone, and never leave the machine.

## Set it up

Each step waits until the one before is right. Nothing here is done without the owner's yes.

1. **Before:** the privacy page has its sentence. The clients at Google and Apple and the `A` record for `admin.tiptop.biskremer.com` are there, not proxied. `admin.yml` was green on `main`, including `publish`. If `publish` can't read its own image, the package is private: the owner makes it public at GitHub, and the job runs again.
2. **Look, change nothing:** `free -m`, `df -h /`, `docker ps`, and `ss -ltn | grep 8791` finds nothing.
3. **The folder,** from a copy of `main`: `admin/deploy/make.sh /root/tiptop-admin-deploy`. In it, `./install.sh` without an image.
4. **Settings:** in `/opt/tiptop-admin/admin.env` put `ADMIN_GOOGLE_CLIENT` and `ADMIN_FIRST`. Both clients are the admin page's own, never the app's, and neither may stand in `/opt/tiptop/server.env`: `grep -c -e <Google's id> -e com.biskremer.tiptop.admin /opt/tiptop/server.env` says 0. `stat -c '%U %a'` still says `root 600`.
5. **The certificate:** the first half of `nginx.conf`, with the machine's own addresses. `nginx -t`, reload. `certbot certonly --webroot -w /opt/tiptop-admin/web -d admin.tiptop.biskremer.com --deploy-hook "systemctl reload nginx"`.
6. **The page:** `systemctl start tiptop-admin-update` takes the newest image that is proven to be ours. `curl -s http://127.0.0.1:8791/health` shows its build. Then `systemctl enable --now tiptop-admin-backup.timer tiptop-admin-update.timer`.
7. **Right before the owner is ready:** the second half of `nginx.conf`, `nginx -t`, reload. Until the first two addresses have their passkeys, their Google login alone is enough. So both sign in now and make them. Nobody goes away before that.
8. **Look:** the app's server still answers. A backup by hand works, and so does putting it back: `tiptop-admin-backup by-hand`, `tiptop-admin-restore by-hand`, then as in "After putting a copy back".
9. **Tell GitHub:** a pull request with an empty file `admin/deploy/online`. From then on it emails the owner when the page doesn't answer, or when the machine went back to an older version.

**Take it off again:** the nginx file away, `nginx -t`, reload. That is enough, and at once. Then `systemctl disable --now tiptop-admin-update.timer tiptop-admin-backup.timer`, `docker stop tiptop-admin`, and `admin/deploy/online` away.

## After putting a copy back

A copy also brings back what was taken away since: a passkey that was removed because it was lost, a used recovery code, a removed Google or Apple sign-in. So right after `tiptop-admin-restore`, everybody signs in, looks through "Your sign-in", removes again what was removed, and makes new recovery codes.

A copy from before the first two addresses signed in makes their Google login alone enough again. With such a copy, take the nginx file away first (`nginx -t`, reload), and open it only when both are ready to sign in and make their passkeys.

## Somebody has lost everything

Only when that person is ready to sign in, because until they have a new passkey their Google or Apple login alone is enough: `docker exec tiptop-admin /tiptop-admin --forget-second-step <email>`.

## When an update changed the data

As in `server/deploy/README.md`: the change goes out alone, is tried on a copy of the real data first, and going back needs the old program and the old data together: `tiptop-admin-restore before-update tiptop-admin:previous`.
