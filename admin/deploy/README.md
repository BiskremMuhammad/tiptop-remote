# Where the admin page runs

On the same machine as Tiptop's server and apart from it: `/opt/tiptop-admin`, one container with its own network, one Docker volume (`tiptop_admin_data`), one nginx file and two timers. It touches neither the server nor the machine's other projects. Of the server it sees one folder, and can only read it: `/opt/tiptop/totals`, with the night's totals (see "Count for the dashboard" in `server/deploy/README.md`).

**The page's name isn't public.** It stands only on the machine and in the owner's own notes: never here, in a pull request, an issue or a workflow. That keeps away the noise and nothing else, so the login may never count on it. Everybody comes through Cloudflare, whose certificate is for all names under the domain and doesn't tell ours. So Cloudflare could read along. Releases are signed on the owner's Mac and don't pass here.

**The scripts are the server's.** `make.sh` copies them from `server/deploy` with the admin page's names, so there is one version to repair. Updates, the signature, backups, going back and what each message means are described in `server/deploy/README.md`. Read `tiptop-admin-` for `tiptop-`, `admin.env` for `server.env` and `/health` for `/v1/health`. What differs:

- The image is `ghcr.io/biskremmuhammad/tiptop-admin`, and only `admin.yml` on `main` may have made it.
- 128 MB of memory, a quarter of a processor. Backups every night at 03:50.
- The data and its copies hold the authenticators' secrets. They belong to root and the program's user alone, and never leave the machine.

## Set it up

Each step waits until the one before is right. Nothing here is done without the owner's yes.

1. **Before:** the privacy page has its sentence. The domain is in the owner's own Cloudflare account, with two-factor sign-in, automatic renewal and the transfer lock on: whoever controls the name can put their own page there, and the admins' passkeys would work on it. `admin.yml` was green on `main`, including `publish`. If `publish` can't read its own image, the package is private: the owner makes it public at GitHub, and the job runs again.
2. **Look, change nothing:** `free -m`, `df -h /`, `docker ps`, and `ss -ltn | grep 8791` finds nothing.
3. **The folder,** from a copy of `main`: `admin/deploy/make.sh /root/tiptop-admin-deploy`. In it, `./install.sh` without an image.
4. **The key,** made on the machine in `/opt/tiptop-admin/tls` (`root 700`), and a request for a certificate for the name. Only the request leaves the machine. At Cloudflare the owner makes from it an origin certificate for this one name, and it goes into the same folder.
5. **At Cloudflare,** for this name only and never for the whole domain: the `A` record, proxied, and a configuration rule with SSL "Full (strict)". The clients at Google and Apple get the name too.
6. **Settings:** in `/opt/tiptop-admin/admin.env` put `ADMIN_HOST`, `ADMIN_GOOGLE_CLIENT` and `ADMIN_FIRST`. Both clients are the admin page's own, never the app's, and neither may stand in `/opt/tiptop/server.env`: `grep -c -e <Google's id> -e com.biskremer.tiptop.admin /opt/tiptop/server.env` says 0. `stat -c '%U %a'` still says `root 600`.
7. **The page:** `systemctl start tiptop-admin-update` takes the newest image that is proven to be ours. `curl -s http://127.0.0.1:8791/health` shows its build. Then `systemctl enable --now tiptop-admin-backup.timer tiptop-admin-update.timer`. A backup by hand works, and so does putting it back: `tiptop-admin-backup by-hand`, `tiptop-admin-restore by-hand`.
8. **Right before the owner is ready:** `nginx.conf` with the name and the machine's own addresses, `nginx -t`, reload. Asked without a name, the machine doesn't show our certificate. Until the first two addresses have their passkeys, their Google login alone is enough. So both sign in now and make them. Nobody goes away before that.
9. **Look:** the app's server still answers, and a backup with both people in it is there. From now on something of the owner's own has to ask the page regularly and tell them when it doesn't answer or stays on an older build: GitHub can't, because its logs are public.

**Take it off again:** the nginx file away, `nginx -t`, reload. That is enough, and at once. Then `systemctl disable --now tiptop-admin-update.timer tiptop-admin-backup.timer`, `docker stop tiptop-admin`.

## After putting a copy back

A copy also brings back what was taken away since: a passkey that was removed because it was lost, a used recovery code, a removed Google or Apple sign-in. So right after `tiptop-admin-restore`, everybody signs in, looks through "Your sign-in", removes again what was removed, and makes new recovery codes.

A copy from before the first two addresses signed in makes their Google login alone enough again. With such a copy, take the nginx file away first (`nginx -t`, reload), and open it only when both are ready to sign in and make their passkeys.

## Somebody has lost everything

Only when that person is ready to sign in, because until they have a new passkey their Google or Apple login alone is enough: `docker exec tiptop-admin /tiptop-admin --forget-second-step <email>`.

## When an update changed the data

A new table that the program from before can simply overlook (`BESIDES` in `src/store.rs`) needs nothing here: the program goes back, the data stays.

Any other change is as in `server/deploy/README.md`: it goes out alone, is tried on a copy of the real data first, and going back needs the old program and the old data together: `tiptop-admin-restore before-update tiptop-admin:previous`.
