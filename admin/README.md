# The admin page

A small program for the few people who run Tiptop. It has its own data file and its own libraries. It can't reach the app's server, open a device, or add one to somebody's account.

## Signing in

- **A passkey** is enough alone: it always demands the finger, the face or the device's password.
- **Google or Apple** is only the first step. The second is a passkey or a code from an authenticator app. Who has none sets it up before seeing anything else. A super admin's second step is always a passkey: an authenticator besides doesn't sign them in.
- **Recovery codes** lead only to a new second step. It ends all other sessions, and whoever still has a passkey makes a new one, so that the lost one can be removed.
- A person is the provider's own number for them, never their address. An address counts only once, when somebody joins. Those in `ADMIN_FIRST` make the first super admins: each once, and only when Google says it.
- **A passkey's name is only a label.** A new one gets who keeps it and the kind of device, if the browser says so. Its person can change it at any time without a fresh proof, and the log keeps both names. It decides nothing.
- A session ends after 15 minutes without use and after 8 hours at the latest.
- Passkeys, authenticators, recovery codes and ways to sign in change only with a fresh proof for exactly that change. Who has a passkey can't use a code for it.
- What we keep of cookies and recovery codes is their hash. The secret of an authenticator is readable in the file: alone it opens nothing.

Neither Google nor Apple gets or gives a secret: the browser brings us their signed token, with a one-time number that belongs to this browser.

## The team

Only a super admin sees or changes it, and each change needs a fresh passkey for exactly that change (`src/team.rs`).

- **An invitation** is for one address, once, for seven days. The link holds a random text of which we keep the hash. Whoever comes needs the link and has to be told by Google or Apple to own the address. Google does that only for Gmail and for a company's own accounts, so any other address works with Apple alone, and not with Apple's hidden ones.
- **Not done in seven days, gone:** until somebody has set up a second step, their Google or Apple login alone is enough. So whoever came with an invitation but never set one up goes when it ends. The program from before there was a team doesn't do that: before going back to it, remove whoever isn't set up yet.
- **A super admin has a passkey first.** After a new role people sign in again.
- **Nobody changes or removes themselves,** so one super admin always stays. With one who goes, or gets another role, the invitations they sent go too.
- **The log** says who did what, for 90 days. The page can't change it.
- "Support" exists, but the page offers it only once there is something for it to do.

## The testers

Who gets new versions first, for super admins and admins (`src/testers.rs`). Each change needs a fresh passkey. The page writes to nobody and holds no key of a store, so it says what a person has to do.

- **Mac:** a random number for each tester stands in their link. `/testers.json` gives anybody the SHA-256 of each, and nothing else. The owner's Mac takes that list and puts it on our website, because this page has no right to. The link shows only when the website has it: before, the app would forget it again.
- **iPhone and Android:** a person adds and removes them at the store, and notes it here. After that our releases reach them by themselves.
- **Gone is gone:** the address goes when nothing is left to undo, and it is never in the log. A copy that is put back also brings back testers who were removed since: remove them again.

## What it shows

Versions, tests, and whether the server, the website and the signer answer. All of it is public anyway, and each value is taken by name (`src/board.rs`), so nothing else gets onto the page. It looks every five minutes at most, and only while somebody who is signed in watches: GitHub allows 60 questions an hour without a login. Watching alone doesn't keep a session alive.

- **What nobody told it, it says so.** iPhone and Android testers have what our own release run handed to the stores, whatever GitHub calls the whole run (`stores` in `src/board.rs`). The stores' public versions need a key, so they are "Not known here yet".
- **It can't decide that something goes out.** "Release to everybody" asks one of a super admin's passkeys that are only for that and sign nobody in (`src/release.rs`). The server locks what it signed and starts the job in the update repository (`src/job.rs`). The job checks the yes with a public half that doesn't stand here. "Hold" and, for a day after a release, "Take back" need no finger: they can only keep something back. Our GitHub app may only start and stop jobs there. Each platform has its own files there, and its name is one of the signed lines. Windows has a list in our own form (`windows.txt`), and there is none before its first version. "Out for everybody" stands there only once the public list says so.
- **Up to three passkeys for releasing** (`src/releasers.rs`). Which of them count stands in the job's own file, and only the setup on the owner's Mac changes that. This page reads it and says so. When it can't be read, all are offered and the job decides, so a look never stops a release. The last one that counts can't be removed here. Removing one here only takes it off the page: the setup on the Mac shuts it out. The first stands in `release_keys`, where the program from before looks for it, the others in `more_release_keys`.
- **It needs three settings:** `ADMIN_RELEASE_APP`, `ADMIN_RELEASE_KEY` and `ADMIN_RELEASE_LOCK`. Without them, or with a wrong one, the page starts all the same and says that releasing from here doesn't work yet. Two rare things need the signer's own window on the owner's Mac: lifting a Stop, and the yes to a build that changes how releases are made. Only then the page has a link to it, and only on a Mac.
- **Pictures** in `page/img/` are twice as large as they are shown. Only they may stay in the browser, for an hour. "Appearance" is kept in the browser too, and nothing else.

## Insights

Every number says what it means, where it is from and how old it is (`src/insights.rs`, `page/insights.js`). What we don't know is said, never drawn as 0.

- **Our own look at the server, every five minutes,** also when nobody watches, kept for 90 days. Without an answer it asks once more after 15 seconds. When the website doesn't answer either, it may be our own line, so the look isn't kept. We look from the same machine: when all of it is away, there is a hole, and a hole counts neither as up nor as down.
- **No downloads and no release times.** Until January 2027 we asked GitHub for them. Updates and new people were one number, so it misled. An older data file still has its tables `ships` and `downloads`, and nobody reads them.
- **How many people use it** comes from `tiptop-count` on the server's machine: three small files, totals only (`src/totals.rs`). Kept for 400 days, each night: all accounts, new ones, and accounts that were online, exactly. By kind of device only "under 5" is kept for anything below five, 0 too. The exact numbers by kind are shown straight from the file, for the last night, 30 days and today so far, and stand in no data file, copy or log of ours. There is no sum of all devices. Once a week also how many of those who joined have two devices and are online (`weeks`), never closer than "a few" below five. The page shows the newest week, and its day. No account, no device and no name is in it.
- **Is it good?** comes from the weekly note of devices whose owner said yes (`packages/protocol/NOTE.md`, `src/notes.rs`, `page/good.js`). `tiptop-notes` on the server's machine writes one file of sums for each finished week, `note-<Monday>.json`, and deletes it after 400 days. They are only read here and never kept. The page shows the newest finished week, and the time of the last twelve. As long as no week is there, it says nothing about it.
    - Below 100 openings nothing is judged. A reason for failures, or lost connections, come first only when at least 5 devices had them.
    - When more notes came than devices were online, no number of that week is shown. By kind of device there are only the server's own groups: how many notes, how many openings, and how many of those worked.
    - A missing week had fewer than 5 notes, or didn't come. Nobody can tell which from here, and the page says so. When you expected some, `systemctl status tiptop-notes` on the machine is the place to look.

The first page has three round buttons and no words: a passkey, Google, Apple. Each has its name for a screen reader and as a tip. Google's and Apple's follow their own rules: their mark, only their colours, the same size.

## Settings

| | |
|---|---|
| `ADMIN_HOST` | The page's name, such as `admin.example.com`. Passkeys belong to it: with another name all of them are lost |
| `ADMIN_GOOGLE_CLIENT`, `ADMIN_APPLE_CLIENT` | Our id at Google ("Web application") and Apple (Services ID). At least one. Return addresses: `https://<host>/in/google` and `/in/apple` |
| `ADMIN_FIRST` | Gmail addresses of the first super admins, with commas between. Never in this repository |
| `ADMIN_TOTALS` | The folder with the totals. Without it nothing is said about use |
| `ADMIN_DATABASE`, `ADMIN_LISTEN`, `ADMIN_BUILD` | The data file (`admin.db`), where it listens (`127.0.0.1:8080`), which build it is |

It speaks plain HTTP and believes the last address in `X-Forwarded-For`, so it needs nginx in front, with `proxy_set_header X-Forwarded-For $remote_addr;`.

Where and how it runs: `deploy/README.md`.

## Commands

```bash
cargo test                      # in this folder
node tests/press.mjs <folder>   # presses both ways to release in Chromium and WebKit. <folder> holds playwright-core. Not in GitHub's checks, so run it after each change of page/
cargo run --example pretend     # with a pretend Google, to see it in a browser
tiptop-admin --backup <file>    # a copy, also while it runs
tiptop-admin --forget-second-step <email>   # for an admin who has lost everything
```
