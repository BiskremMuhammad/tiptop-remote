# Threat model

What Tiptop Remote protects, from whom, and what it does not. Every row says what stops the attack today. A row without protection says so. Written before any outside review: a reviewer should start here.

**The one promise:** nobody gets into your computer without your fingerprint, your face or your PIN, each time, on a device you already trust.

## What is worth attacking

1. Control of a computer: its screen, keyboard, mouse, clipboard and files
2. The list of devices that may open it
3. The recovery code and the PIN
4. What the server learns: which devices you have and when they are online

## The doors

| Door | Opens with |
|---|---|
| 1. Your own device | A device on the list **and** its owner's biometric for this one connection. Or the PIN, which also needs that device's own key |
| 2. A new device on the account | Signing in **and** approval on a device already on the list, with the biometric, after comparing six digits on both screens. Or signing in **and** the recovery code |
| 2b. A new device without an account | Pairing opened by hand on the computer, six digits compared on both screens, and the biometric on both sides |
| 3. Helping someone | Not built. Off until it has its own design and review |
| 4. A computer's wallpaper, and nothing else | A device on the list, without its owner. It can't lead to the other doors |

## Who might try

### Someone on the same network
| Attack | What stops it |
|---|---|
| Listen, or change what is sent | A fresh key for each connection, and ChaCha20-Poly1305 on every message |
| Pretend to be your computer | The host proves its key before you are asked for anything. A new one needs the six digits |
| Sit in the middle while pairing | Both sides commit before they reveal, so an attacker has one guess in a million, and you compare the digits |
| Replay an old connection | Every signature covers this connection's own transcript |
| Keep the computer busy | Small messages only until the caller is known, at most 64 unknown ones, a time limit, and a limit on what is kept |

### Someone who has your Google or Apple account
| Attack | What stops it |
|---|---|
| Add their own device | A device of yours must approve it. They can make the question appear on your screen, so **never approve one you didn't start** |
| Ring your devices over and over | At most 5 times a day, and not for a week after you said no twice. **Not stopped:** they can use up the 5, and then your own new device rings nothing that day. Its request is in the app all the same |
| Use up the limits so that you can't remove a device | Limits count per device, never per account |
| Delete the account | Needs the biometric on a device on the list |
| Use an Apple id that was made with your Gmail address | It leads to your account, and there it can do no more than the rows above say. They needed your mailbox once for it, and learn that you have an account |
| Move a sign-in that was joined to your account to an account of their own | **Not stopped.** It opens nothing and shows nothing of yours. Your list stays, and so does the sign-in that made the account. But it lasts: also when you have your Apple or Google account back, that way leads to their account, and only they can delete it. If you then lose all your devices, you need the other sign-in and the recovery code. Settings can show that the sign-in is gone |
| Make an account first, with an Apple id on your Gmail address, so that your first sign-in with Google leads to theirs | They needed your mailbox once for it. Your device joins only when you say that the codes match, so **never say so for a device that isn't yours**: theirs could then open your computer. If your sign-in is kept there all the same, it can leave and start an account of its own while the server takes new ones, and nobody there has to agree. Only the sign-in that made an account can't leave it. **Not in the apps yet.** Until it is, and was reviewed, the server doesn't look at addresses at all where new accounts are open, and they are only turned on while the owner of the server knows everybody who has an account on it |

### The server, or whoever breaks into it
| Attack | What stops it |
|---|---|
| Add a device, or change the list | Every change is signed by a device on the list, and every app checks the whole chain itself |
| Read or change what passes through the relay | It is the same encrypted connection as on your own network. The server only sees its size and times |
| Swap the new device while it is being added | The six digits differ |
| Hide that a device was removed | **Not stopped.** The app shows when the list was last checked. The removed device still needs your biometric to open anything |
| Refuse to work | **Not stopped.** Devices on the same network still open each other |
| Notify you for nothing, not at all, or with false words | **Not stopped.** It can write anything in Tiptop's name, also a warning with a web address. A notification can't approve, open or read anything, and Tiptop never asks for your PIN or recovery code because of one |
| Join a sign-in that isn't yours to your account | It can, and gains nothing by it: a new device still needs a yes from one of yours, or the recovery code |
| Learn your device names and when you are online | **Not stopped.** It has to know who may connect to whom. Your email passes by when you sign in and isn't kept, only a fingerprint of a Gmail address, so that Apple and Google open the same account. Whoever breaks in and gets the fingerprints' key too can try addresses against it. It never gets the PIN, the recovery code, or anything they could be guessed from |

### Apple and Google, which deliver the notifications
| Attack | What stops it |
|---|---|
| Learn what waits for you | They get the same fixed words for everybody, and no name, account or device from us. Google delivers only to Android. **Not stopped:** each knows which of your devices it reaches have Tiptop, their network addresses, and when one asked to be added. Several that ring at the same moment probably belong together |

### Someone who steals our key for notifications
| Attack | What stops it |
|---|---|
| Notify people for nothing | **Not stopped** until the key is deleted at Apple or Google. With Google's key that may be every Android phone with Tiptop at once. It opens nothing |
| Write false words in Tiptop's name | On Android the app shows only its own words, whatever comes. **Not stopped** on Mac, iPhone and iPad for somebody who also knows the device's address. Tiptop never asks for your PIN or recovery code because of a notification |

### Someone holding a device of yours
| Attack | What stops it |
|---|---|
| Open a computer with a locked phone | The phone's lock |
| Open a computer with an unlocked phone | The biometric or the PIN, every time |
| Guess the PIN | Five tries, counted on disk before each check. Then it is off until the biometric is used |
| Know the phone's own passcode | **Not stopped.** The system accepts it in place of the biometric, as you decided. Remove a lost device from another one |
| Turn on hosting, add a device or change the PIN on an unlocked computer | Each asks for the owner |

### A device on your list that was taken over
| Attack | What stops it |
|---|---|
| Open your other computers without you | Its own secure chip asks for the owner each time |
| Freeze the account with an entry that some apps read and others don't | One strict form, checked the same way everywhere |
| Remove your other devices | Needs the biometric there. If it happens, the recovery code brings the account back |
| Stay in after it was removed | Open sessions end at once, from either side |
| Get files you didn't choose from the device you are using | It only gets what you drop or paste. Links are never followed, and a file that was swapped after you chose it isn't sent |
| Slip you other files than the button said | Refused when the number or the first name differs. Everything is marked as downloaded, so the system checks it before it runs |
| Fill your memory or disk, or hang your app | Limits on every message and on everything that waits, and the free space is checked first |
| Keep a session open by sending files very slowly | **Not stopped.** A transfer that hangs doesn't count as use, one that crawls does |
| Take any file from a computer while you have it open | **Not stopped.** Whoever controls the mouse can copy anything there |
| Record what you do while you are inside it | **Not stopped.** A computer that is taken over sees everything typed on it |

### Somebody who wants to send you a false update of the Mac app
| Attack | What stops it |
|---|---|
| Change an update, or the list of versions, on the way or on our website or GitHub | Both are signed with a key that is on neither. Checked before anything is unpacked. Tried with throwaway keys: `make test-updates` |
| Bring back an older version with a known fault | The list is signed, and the version inside the file is looked at too |
| Use our Apple certificate alone | Not enough without the update key. Nothing can take that key's place |
| Steal the update key **and** break into our website | The app takes only Tiptop itself, signed by our team at Apple. It checks that before anything is put in. **Not stopped** if our Apple certificate is stolen as well |
| Hide that there is a new version | **Not stopped.** Whoever controls the website or the network can go on showing the old list |
| Interrupt somebody with an update | It waits while this Mac is open, has another one open or adds a device |

### Somebody after your wallpapers
| Attack | What stops it |
|---|---|
| Fetch wallpapers with a **locked** stolen phone | The phone's lock. Our app doesn't run there, and the stored pictures can't be read |
| The same with an **unlocked** one | The app's own lock on a phone. On a computer **not stopped** |
| Fetch them from a device that was **taken over** | **Not stopped** until it is removed. It gets the newest wallpaper of each computer that is on, and learns when that changes. No screen, input, clipboard, files or PIN. A computer that hasn't heard of the removal yet goes on answering |
| Fetch them as another program of the same user on a Windows PC | **Not stopped**, because there such a program can use the device key (known limit) |
| Turn a visit into an opened computer | Two separate ways in the host. After a wallpaperRequest it accepts nothing but confirmations |
| Fetch them as a stranger, as the server, or with your Google or Apple account | The signature of a device on the signed list |
| Send a picture that attacks the app which opens it | One simple format, read by our own strict check first. A mistake in the system's own JPEG decoder is **not stopped**. New with visits: a computer on your list that was taken over can try this without you opening it. The same picture can't crash the app twice |
| Send a picture that shows something false or ugly | **Not stopped.** It only appears inside the drawn screen, never as text or a button. Turning off the wallpaper of that computer removes it |
| Get something else into the picture that a Mac takes of its wallpaper | Only taken when the app can't read the wallpaper's file, while one of your devices has the Mac open. Only of the one window that macOS draws the wallpaper in, and not when that isn't certain. Before macOS 14.2 a window attached to it would be in the picture too. The picture is kept sealed and out of backups |
| Keep the wallpapers on a device that was removed | It deletes them when it learns that it was removed. **Not stopped** while it is offline, or if it was taken over |

**What others learn.** The server sees which device calls which computer, when, and roughly how much: so it now learns that your app is in front, even if you open nothing. It can guess that a call was only for a wallpaper, not which one. It already knows your devices and when they are online. Somebody on your own network sees that two devices talked, and the rough size. Neither can read, swap or send a picture.

### Other software on the same computer
| Attack | What stops it |
|---|---|
| Use the key that opens your computers | It is in the secure chip, and the system asks for the owner |
| Read the device key, and guess the PIN from the stored record | On a phone the system keeps apps apart. On the Mac the keys are in the system keychain, where macOS lets only this app in. Seen working with a signed test program, **not yet** with the app and real keys. **Not stopped yet** on Windows |
| Use a copy of the Mac's old key files, made before the update that moved them, or found in a backup | **Not stopped.** It only works on that same Mac, but there it works for good, also after the PIN is changed: moving the keys doesn't change them |
| Put itself on the Mac's list of trusted devices, swap a computer on it, or make up an account | The keychain holds a fingerprint of each list. One that doesn't fit is refused, and nobody can open the Mac until its owner sets it up again. Seen working with a signed test program, **not yet** with the app and real lists. **Not stopped yet** on Windows |
| Put an older list back, to bring back a removed device or get new tries at the PIN | The same: only the newest list fits. **Not stopped yet** on Windows |
| Change the Mac's lists before the first start of the version that protects them | **Not stopped.** That start believes what it finds, once |
| Put made-up files of an older version on a Mac that never ran Tiptop | **Not stopped yet.** The first start takes them for an update. The attacker then has chosen the Mac's own identity and has a copy of its device key, and chose the lists, the account and the PIN. Stopped once `OldFiles.swift` is deleted |
| Swap an old key file or list while the update is unfinished | The first start wrote down their fingerprints in the keychain. Another file is refused, and another key never gets to the chip |
| Crash the Mac with a damaged old key file | **Not stopped.** A note is meant to stop the same file from doing it at every start: after a crash within 30 seconds, a person has to say so before the chip gets it again. Other software can delete the note, or put another file there before the first start. It can also crash the chip without Tiptop |
| Turn on hosting without the owner | The setting is kept with the lists. Changed by anything else, hosting is off. Turning it off needs nobody |
| Make the keychain fail, so that the Mac uses files again | It never does. Tiptop doesn't start until the keychain answers |
| Damage or delete the Mac's lists, to keep its owner out | **Not stopped.** It opens nothing. The owner sets the lists up again |
| Read the keys from the memory of the running Mac app | macOS lets no other program attach to it. `make` refuses to finish a copy where that isn't so |
| Sign itself as Tiptop, on the Mac where Tiptop is built | **Not stopped.** Whoever can use the team's certificate there can make a program that macOS takes for Tiptop |
| Read the shared clipboard | **Not stopped.** Any app can read the clipboard. What password managers mark as secret is never shared |

## Before the public can use it

- [ ] An outside expert reviews the handshake and the account rules, or a proven one (Noise, TLS 1.3) replaces ours
- [ ] Keys move into the system keychain. Mac: built, works in a signed test program, and has to be seen working in the app with real keys. Windows: open
- [ ] The lists of trusted devices and the account can't be changed by other software. Mac: built, works in a signed test program, and has to be seen working in the app with real lists. Windows: open
- [ ] `OldFiles.swift` is deleted, so a new Mac believes no files. First every Mac of the owner has to be updated
- [ ] Real Google and Apple sign-in is tested, including a token meant for another app
- [ ] The relay has a limit on traffic, and its server runs behind TLS
- [ ] A decision: what happens to an account when every device and the recovery code are lost. Today it stays locked for good
- [ ] Somebody whose sign-in was kept at another person's account can start their own. The server can do it, the apps don't offer it yet. Until then the server only looks at addresses while it takes no new accounts
- [ ] Helping someone gets its own design, with a clear warning about support scams
