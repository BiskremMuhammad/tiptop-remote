# Threat model

What Tiptop Remote protects, from whom, and what it does not. Every row says what stops the attack today. A row without protection says so. Written before any outside review: a reviewer should start here.

**The one promise:** nobody gets into your computer without your fingerprint, your face or your PIN, each time, on a device you already trust.

What this doesn't cover is a device of yours that somebody has taken over. If you set a PIN, they can work it out, and then open those of your computers that have it, without you. And one use of your biometric there can be turned into something else, for example into a device or a PIN of theirs. See "A device on your list that was taken over".

## What is worth attacking

1. Control of a computer: its screen, keyboard, mouse, clipboard and files
2. The list of devices that may open it
3. The recovery code and the PIN
4. What the server learns: which devices you have and when they are online

## The doors

| Door | Opens with |
|---|---|
| 1. Your own device | A device on the list **and** its owner's biometric for this one connection. Or, if the computer has one, the PIN together with that device's own key. That key doesn't ask you |
| 2. A new device on the account | Signing in **and** approval on a device already on the list, with the biometric, after comparing six digits on both screens. Or signing in **and** the recovery code. The comparing is done by the apps. The list itself proves only the signature |
| 2b. A new device without an account | Pairing opened by hand on the computer, six digits compared on both screens, and the biometric on both sides |
| 3. Helping someone | Not built. Off until it has its own design and review |
| 4. A computer's wallpaper, and nothing else | A device on the list, without its owner. It can't lead to the other doors |

A device that may open a computer sees every display that is on, not only the main one, also one that is connected while it is inside, such as an iPad or a TV. It can change between them, and nobody there is asked. It can also get a small picture of each of them without changing to it. Before opening it learns nothing about them, not even how many there are. Right after opening, what you type can go to a window on a display you don't see.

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
| Ring your devices over and over | At most 10 times in any 10 minutes. **Not stopped:** somebody with only your sign-in can go on like that day after day, and a no doesn't stop it. While they use up the 10, your own new device may ring nothing. Its request is in the app all the same. Ringing gets them no further: a yes still needs your biometric and the same six digits on both screens. **What you can do:** say no, and change the password of your Google or Apple account, so that no more of their devices can sign in. One that already waits can go on asking without it. Against that you can turn off Tiptop's notifications, and requests still show in the app. Deleting your Tiptop account and starting again ends it |
| Use up the limits so that you can't remove a device | Limits count per device, never per account |
| Delete the account | Needs the biometric on a device on the list |
| Use an Apple id that was made with your Gmail address | It leads to your account, and there it can do no more than the rows above say. They needed your mailbox once for it, and learn that you have an account |
| Move a sign-in that was joined to your account to an account of their own | **Not stopped.** It opens nothing and shows nothing of yours. Your list stays, and so does the sign-in that made the account. But it lasts: also when you have your Apple or Google account back, that way leads to their account, and only they can delete it. If you then lose all your devices, you need the other sign-in and the recovery code. Settings can show that the sign-in is gone |
| Make an account first, with an Apple id on your Gmail address, so that your first sign-in with Google leads to theirs | They needed your mailbox once for it. Your device joins only when you say that the codes match, so **never say so for a device that isn't yours**: theirs could then open your computer. If your sign-in is kept there all the same, it can leave and start an account of its own while the server takes new ones, and nobody there has to agree. Only the sign-in that made an account can't leave it. **Not stopped:** that your first device waits there, that they are notified, and that they see its name. We chose this so that Apple and Google open one account without another question. If you have no other device with Tiptop, there are no codes to compare: press "Start your own" |

### The server, or whoever breaks into it
| Attack | What stops it |
|---|---|
| Add a device, or change the list | Every change is signed by a device on the list, and every app checks the whole chain itself |
| Read or change what passes through the relay | It is the same encrypted connection as on your own network. The server only sees its size and times |
| Swap the new device while it is being added | The six digits differ |
| Hide that a device was removed | **Not stopped.** The app shows when the list was last checked. To open a computer that hasn't heard of it, the removed device needs your biometric or, if that computer has one, your PIN, which whoever controls the device can work out |
| Refuse to work | **Not stopped.** Devices on the same network still open each other |
| Notify you for nothing, not at all, or with false words | **Not stopped.** It can write anything in Tiptop's name, also a warning with a web address. A notification can't approve, open or read anything, and Tiptop never asks for your PIN or recovery code because of one |
| Join a sign-in that isn't yours to your account | It can, and gains nothing by it: a new device still needs a yes from one of yours, or the recovery code |
| Learn your device names and when you are online | **Not stopped.** It has to know who may connect to whom. Your email passes by when you sign in and isn't kept, only a fingerprint of a Gmail address, so that Apple and Google open the same account. Whoever breaks in and gets the fingerprints' key too can try addresses against it. It never gets the PIN, the recovery code, or anything they could be guessed from |
| Learn from the weekly note how somebody uses Tiptop | It comes only after a yes, and without an account, a device or a name. **Not stopped:** in the moment it arrives, the server could see which internet address it comes from. That it only adds it up and writes nothing else down is a promise, not a lock: `NOTE.md` |
| Send false weekly notes, which anybody can | Three for an address, then one every 8 hours, and 5,000 a day. **Not stopped.** More notes than devices are marked as doubtful, and nothing ever happens by itself because of these numbers |

### Apple and Google, which deliver the notifications
| Attack | What stops it |
|---|---|
| Learn what waits for you | They get the same fixed words for everybody, and no name, account or device from us. Google delivers only to Android. **Not stopped:** each knows which of your devices it reaches have Tiptop, their network addresses, and when one asked to be added. Several that ring at the same moment probably belong together |

### Someone who steals our key for notifications
| Attack | What stops it |
|---|---|
| Notify people for nothing | **Not stopped** until the key is deleted at Apple or Google. With Google's key that may be every Android phone with Tiptop at once. On 28 December 2026 we tried one such message, to a condition instead of a phone: Google refused it (`400 INVALID_ARGUMENT`), and nothing was sent. Other ways were not tried. An Android phone makes a sound for at most 10 of them in any 10 minutes; the rest come silently. It opens nothing |
| Write false words in Tiptop's name | On Android the app shows only its own words, whatever comes. **Not stopped** on Mac, iPhone and iPad for somebody who also knows the device's address. Tiptop never asks for your PIN or recovery code because of a notification |

### Someone holding a device of yours
| Attack | What stops it |
|---|---|
| Open a computer with a locked phone | The phone's lock |
| Open a computer with an unlocked phone | The biometric or the PIN, every time |
| Guess the PIN | By hand: five tries on each computer, counted on disk before each check. Then it is off there until the biometric is used, or a newer PIN arrives. This doesn't stop somebody who has taken over one of your devices: see below |
| Know the phone's own passcode | **Not stopped.** The system accepts it in place of the biometric, as you decided. Remove a lost device from another one |
| Walk up to a computer you opened from afar, after you left it | A Mac locks again if its screen was locked when you opened it, or at any moment while you were inside. **Not stopped** if it never was locked, while you are inside, for up to 20 seconds after a line broke, when Tiptop is killed there, or when the system doesn't take the lock: after 10 tries the screen stays open, when quitting after 5 seconds. **Not stopped** on Windows: a PC that is unlocked when you leave stays so. A locked one can't be unlocked through Tiptop at all |
| Turn on hosting, add a device or change the PIN on an unlocked computer | Each asks for the owner |
| Find out later what was typed or dictated on a phone or tablet | iPhone and iPad: only what is being written right now is kept, in memory. A typed word, at most 60 characters, is dropped when it ends, with the next key or click, with another keyboard, or after 30 seconds without typing. Dictated words, at most 2,000 characters, are dropped 10 seconds after the dictation, or after a minute of silence. Leaving, a card, the lock or another app in front drop everything at once, also what wasn’t sent. Nothing is logged. Dropped means that Tiptop no longer holds it, not that the memory is wiped. **Not stopped:** the keyboard belongs to the system or to another maker. It sees what is typed with it and may learn it, although correction and suggestions are off. Depending on language and settings Apple may get what is spoken |

### A device on your list that was taken over
| Attack | What stops it |
|---|---|
| Open your other computers without you | The device's secure chip asks for the owner each time. **Not stopped on computers that have a PIN.** Every device that has the PIN keeps a record to check it against. Whoever controls the device can try all million PINs there, and no computer counts those tries. We estimate hours on an ordinary computer, and perhaps minutes with a strong graphics card. With the device's own key they can then open each of your computers that is on, lets itself be opened and has this PIN, as often as they like, and nobody is asked. It ends when the device is removed, on each computer that has heard of it. **What you can do:** set no PIN, which helps against this guessing, for every kind of device. If a device was taken over, remove it first, then set a new PIN on another one, and open each of your other computers once with the biometric. Until then the old PIN still works there. Never open the removed device again: opening it with the biometric would hand it the new PIN's record |
| Bring in a PIN of their own | A PIN counts only with a biometric signature by a device on your list, also where none is set, on computers and phones alike. **Not stopped** when you use the biometric on the device that was taken over: its software can have the chip sign a PIN change instead, also one dated later. Then its PIN can go to all your devices, and opening them asks nobody. That is worth as much as adding a device, but it is easier to miss: the list shows no new device. Only "Your PIN" in Settings says that one is set, or your own stops working |
| Use your biometric for something else | **Not stopped.** When you use it on a device that was taken over, its software can have the chip sign something other than the screen says, for example an entry that adds a device of theirs. That one can then open your computers without asking you. It shows in the list on your devices |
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
| Point a Mac at another list, as a program of its own user | Every list and every file must still be signed with the update key, and nothing older goes in |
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
| Read the device key, and guess the PIN from the stored record | On a phone the system keeps apps apart. On a Mac the keys are in the system keychain, where macOS lets only this app in. Seen working with a signed test program, **not yet** with the app and real keys. **Not stopped on Windows:** any program that runs as you can do it, without an administrator. **Not stopped anywhere** for software that controls the whole system. What follows is in "A device on your list that was taken over" |
| Use a copy of the Mac's old key files, from before 24 December 2026, for example found in a backup | **Not stopped.** It only works on that same Mac, but there it works for good, also after the PIN is changed: moving the keys doesn't change them |
| Put itself on the Mac's list of trusted devices, swap a computer on it, or make up an account | The keychain holds a fingerprint of each list. One that doesn't fit is refused, and nobody can open the Mac until its owner sets it up again. Seen working with a signed test program, **not yet** with the app and real lists. **Not stopped yet** on Windows |
| Put an older list back, to bring back a removed device or get new tries at the PIN | The same: only the newest list fits. **Not stopped yet** on Windows |
| Put made-up keys and lists on a Mac before Tiptop's first start there | They are ignored: keys and fingerprints only come from the keychain, and the chip never gets a key from a file |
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
- [x] A new Mac believes no files of older versions
- [x] A decision: opening by PIN stays, though a device that was taken over can work the PIN out. It is off until a PIN is set
- [ ] Real Google and Apple sign-in is tested, including a token meant for another app
- [ ] The relay has a limit on traffic, and its server runs behind TLS
- [ ] A decision: what happens to an account when every device and the recovery code are lost. Today it stays locked for good
- [x] Somebody whose sign-in was kept at another person's account can start their own, in all apps
- [ ] Helping someone gets its own design, with a clear warning about support scams
