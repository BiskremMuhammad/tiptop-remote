# The weekly note

Somebody who said yes lets this device tell us once a week how well Tiptop works for them. This is the exact form, the same in all four apps. Examples to test with, right and wrong: [`vectors/note-v1.json`](vectors/note-v1.json). Without a yes nothing of this is counted or sent.

**It names nobody.** No account, device, name, language, country or time of day. The server adds it to sums and drops it.

## Sending

`POST /v1/note`, JSON, at most 1024 bytes. On a connection of its own, without `Authorization` and cookies: a request with either is refused. Add no name of the app or system to the headers.

- **The week** is a whole one in UTC, Monday to Sunday. The server takes it only in the week after it. The first one is 2027-01-04.
- **When:** once, at a random moment in the first two days after the week. If the app wasn't open then, after it was open for 1 to 10 minutes more, all times together: on a phone it is often open only for a moment. Never in the first minute after the app was opened or came back, however little is left: the same internet address signs in to the account right then, and nobody may be able to match the two. Waking from sleep is coming back. Never while the app is in the background. After the following week it is thrown away.
- **Mark it as sent first, then send it, and never try again.** The answer doesn't matter: 200, 400, 404 while the entrance is closed, 413, 429, or none. The app says nothing about it.
- **A week without an opening is sent too,** with zeros, as long as the person had said yes before it ended.
- Debug copies and tests never send.

## What counts

Only openings of the owner's own computers, by the device in the hand. Not pairing, not helping somebody, and not an opening that the person called off. An opening and its session belong to the week in which the opening began. A session that still runs when the note is sent counts up to then, and the rest is lost. After 100 openings in a week the app stops counting, also their time.

So that all four apps count alike:

- **`worked`:** its first picture was on the screen. An opening whose session ended before that failed: if the line ended (ended, stoppedAnswering) it is `line`, and if the person left it isn't counted at all.
- **`lost`:** after the first picture the connection ended without the person here: the line, or Tiptop was quit on the other computer. Closing it here never counts, in whatever way.
- **`picture`:** the time begins when the person's fingerprint, face or PIN is done, the last time if there were several, and ends with the first picture. 1 second is already `1to2`, 2 are `2to5`, 5 are `over5`.
- **`line`:** straight over this network is `home`, through our server is `internet`. The one with more openings that worked counts, and the same number of each is `both`.
- **`app`:** `newest` only if the app's own last look for updates found nothing newer, otherwise `unknown`. Never ask the server or anybody else just for this.
- **`rougher`:** no app can tell this today, because only the other computer knows. So it is missing everywhere.
- **`clipboard`:** a text that was copied during the session went over, in either direction. Only yes or no, never how much or what. What was copied before the session and comes along at its start doesn't count.
- **`files`:** one began to go over, in either direction. **`secondDisplay`:** the person chose another display. **`keyMapping`:** a key went over as another one, because "Alt works as Command" is on. **`zoom`:** the picture was closer than all of it.
- **`dictation`:** the Mac can't tell, because the system does that itself. So it is missing there. Elsewhere it is words that were spoken into the on-screen keyboard and went over. Only yes or no, never what was said or how much.
- **A phone that left the app for a moment** and comes back to the same session, or not in time, had one opening. What ends while the app is away was closed here, so it isn't `lost`.
- **The question** comes once, after the third opening that worked and its session are over. That number is the only thing kept before an answer. Never over an open session, and not in the moment in which somebody comes back to the app.

## The fields

One object, in any order. Everything is required unless it says "may be missing". **Leave a field out when the app can't tell. Never send `null`.** Any other field, a field twice, another type or another word, and the whole note is refused.

| Field | Value |
|---|---|
| `note` | `1`, this form |
| `week` | the Monday it began, `"2027-01-04"` |
| `kind` | this device: `"mac"`, `"windows"`, `"ios"` (also iPad), `"android"` |
| `app` | its version: `"newest"`, `"before"` (the one before), `"older"`, `"unknown"` |
| `opened` | 0 to 100: how often a computer was to be opened |
| `worked` | of those, how often its screen came |
| `lost` | of those that worked, how often the line was lost |
| `failed` | an object with all seven numbers, see below |
| `picture` | usual time until the picture, in seconds: `"under1"`, `"1to2"`, `"2to5"`, `"over5"`. May be missing |
| `minutes` | connected, all sessions of the week together, rounded to the nearest 5, and 3000 at most. From the first picture to the end. Time on Tiptop's own pages doesn't count |
| `days` | on how many days in UTC a session began, 0 to 7. Never which. Also for a first week that wasn't whole |
| `line` | `"home"` (mostly the same network), `"internet"`, `"both"`. May be missing |
| `rougher` | the picture was less sharp because the line was slow: `"never"`, `"some"` (in some sessions), `"most"`. May be missing |
| `computers` | which kinds were opened and worked: `{"mac": true, "windows": false}` |
| `used` | `clipboard`, `files`, `secondDisplay`, `keyMapping`, `dictation`, `zoom`, each `true` or `false`. Each may be missing, the object not |
| `firstNote` | none went out from this device since this was last switched on. Switching it off forgets everything, so a device can say this more than once |
| `firstInBlock` | the first week in this block with an opening. Blocks are four weeks, counted from Monday 2027-01-04. Said twice in a block if it was switched off and on again in between |

"Usual" is the group with the most openings in it. If two have the same number, the slower one.

**They have to fit together,** or the note is refused:

- `worked` and the seven reasons are together at most `opened`. `lost` is at most `worked`.
- `days` is at most `worked`, and at least 1 if one worked.
- If none worked, `minutes` and `days` are 0, `picture`, `line` and `rougher` are missing, and nothing in `computers` or `used` is `true`.
- If none was opened, `firstInBlock` is `false`.

## Why an opening failed

Each case of `OpeningProblem` has one place. Every app has a test that fails when a new case has none.

| In `failed` | Cases |
|---|---|
| `noAnswer` | noAnswer, notRunning |
| `line` | noInternet, endedTooSoon |
| `notAllowed` | saidNo, notSignedInThere |
| `noPicture` | noPicture, pictureNotAllowed |
| `pin` | pinChanged, noPINThere, pinLocked, cannotAsk |
| `version` | otherVersion |
| `other` | every other one: tooManyTries, notProved, otherOne, keyRefused, tookTooLong, broken, ownKey, notSaved, failed |
| not counted at all | otherAnswered, alreadyKnown, notAdding, which are pairing. After an opening that worked: ended and stoppedAnswering, which are `lost`, and unused |

## What the server does with it

- From one address (IPv6: a /64) it takes 3, then one more every 8 hours. From everybody together 5,000 a day. It remembers addresses for this only in memory, for a day at most, and writes none down.
- Each field goes to its own sum, and no two fields are put together. Of each reason in `failed`, and of `lost`, there are two sums: how many openings, and how many devices had it. The usual length of a session is worked out from `minutes` and `worked` before the note is dropped.
- The one exception: the number of notes, `opened` and `worked` are also added up for each `kind`. When the week is over, a kind with fewer than 10 notes joins "others". While those are fewer than 10, the smallest other group joins them. If only one group is left, there is nothing by kind for that week. The sums of the single kinds are then deleted.
- The sums go to a file after every fifth note, in no copy of the database. When the week takes no more notes and had fewer than 5, they are deleted.
- Whoever runs a server turns it on with `TIPTOP_WEEKLY_NOTE=1`.
