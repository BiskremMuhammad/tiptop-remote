# Design

One look for Mac, iPhone, iPad, Android, Windows and the website. Screens use only the values and parts below. If something is missing, change this file first, for all platforms.

**The idea:** one computer centre stage, its name, one button. Warm, deep, quiet. Few words.

## Colours

Light / dark. The names are the same in every `Theme` file.

| Name | Light | Dark | For |
|---|---|---|---|
| `base` | `EFEAE4` | `171210` | The ground of every page |
| `glow` | `F8F5F1` | `241C18` | The light behind the computer, centre 38 % from the top |
| `text` | `241D19` | `F5EEE7` | What matters |
| `soft` | `695E56` | `AB9D92` | What explains |
| `accent` | `9F5437` | `DD9A76` | Links, the chosen one, problems |
| `button` / `buttonText` | `2A211C` / `FBF7F2` | `F3E9DF` / `231A15` | The main button |
| `panel` | `FBF9F6` | `2A211D` | Cards, sheets, groups of settings |
| `raised` | `FFFFFF` | `4A3D36` | The chosen one in a group, menus |
| `fill` | `463022` 7 % | `FFEBDC` 8 % | Fields, number keys, what the mouse is over |
| `line` | `3C281C` 10 % | `FFEBDC` 9 % | Lines between rows |
| `shadow` | `4A3020` 20 % | `000000` 42 % | All shadows |
| `online` | `6FA36B` | `6FA36B` | Only the dot beside "Online" |

- `soft` and `accent` reach 4.5 : 1 on `base`, `glow` and `panel`. On `fill`, words are `text`; `soft` only there where it also reaches 4.5.
- A state is never told by colour alone. No red: a problem is `accent` and says what to do.

## Text

The system's own font. Sizes follow the system's text size on every platform.

| Name | Mac, Windows | iPhone, iPad | Android | Weight | For |
|---|---|---|---|---|---|
| `title` | 28 | 30 | 30 | semibold | The one title of a page, a computer's name on the stage |
| `heading` | 20 | 22 | 22 | semibold | Title of a card, a person's name, the recovery code (monospaced) |
| `body` | 15 | 17 | 16 | regular; medium in rows, semibold on buttons | Everything else |
| `small` | 13 | 15 | 14 | regular | Notes, links, top row, messages |
| `code` | 44 | 44 | 44 | semibold, monospaced | Six digits that two people compare |

Nothing is smaller than `small`. The digits on number keys are 26. The website uses larger titles, but the same colours and buttons.

## Space, corners, shadows

**Space:** 4, 8, 12, 16, 24, 32, 48. Page edge 16 on phones, 24 elsewhere. Text never runs wider than 420, settings never wider than 560.

| Corner | For |
|---|---|
| 10 | Something inside something else: one choice of a group, a menu entry, a key |
| 14 | A field, a tile, a group of choices, a menu |
| 20 | A group of settings, a row of the list, a message |
| 26 | A card, a sheet |
| capsule | Buttons |

| Shadow | Down | Blur (CSS, Android, Windows) | Radius (SwiftUI) | For |
|---|---|---|---|---|
| `ground` | under the device | 68 | 34 | The computer on the stage; smaller in a row |
| `lift` | 20 | 90 | 45 | Cards and sheets |
| `float` | 8 | 36 | 18 | Messages, the round button, tips |

Always wide and faded. If a shadow has a visible edge, it is wrong. Everything else has none.

## Movement

| Name | Time | Curve | For |
|---|---|---|---|
| `press` | 0.15 s | ease out | A button gives way to 97 % |
| `quick` | 0.25 s | ease out | Fading in and out, pages, cards |
| `glide` | 0.5 s | 0.3, 0.9, 0.3, 1 | Carousel to list, the device turning to face you |
| `settle` | 0.6 s | 0.3, 0.9, 0.3, 1 | Things that find their place |
| `dive` | 0.8 s | 0.65, 0, 0.2, 1 | Into a computer's screen and out |

With reduced motion, all of it is one crossfade of 0.2 s.

## Parts

**Main button.** Capsule, `button`, height 44 (phones and tablets 50), at least 132 wide, 32 inside at each side. One on a screen; the only exception is the home page with Another computer. Off: 35 %. While it works, it stays in place and can't be pressed again.

**Link button.** `accent`, `small`, no ground, 8 above and below its words, so that two long ones never read as one. At most two under a main button: the other way, then the way out.

**Quiet button.** `soft`, `small`. Only in the top row, one word for the one way on or back: Done, Cancel, Not now, Leave.

**Top icon.** `soft`, one of the system's icons, 44 x 44 to press, no gap between two of them. Only in the top row of the home page: List, Help, Settings. Help is a question mark in a circle, Settings a gear. The mouse and screen readers say the name. Words and icons never stand side by side there.

On phones and tablets a page scrolls below its top bar, never under it, and fades out there.

Everything one can press is at least 44 high on iPhone and iPad, 48 on Android, 28 with a mouse. The keyboard's focus ring is 2, `accent`, 3 outside. On a row in a group it lies inside instead, 8 out from the words at the sides, 4 in from the lines, corner `inner`, because the group would cut it off.

**Page with one question.** For the first start, adding a device and opening. The device or the code in the middle, below it `title`, at most one note, one main button, at most two links. The way out never moves.

**Card.** Asks something while the rest waits. Width 400, 32 inside (phones 24), 12 between parts, corner 26, `lift`, over `base` at 70 %. From top to bottom: heading, note, content, main button, links. The words scroll when they are long, the buttons stay visible.

**Row.** Name in `body`, note in `small` with `soft`, one control at the end. At least 56 high, 64 with a note, 12 above and below. A note is one line; it says what the name doesn't.

**Row that leads somewhere.** All of it can be pressed. An arrow out at its end means the browser, a chevron a page in the app; both turn round from right to left. What stands at the end is in `small`, `soft`, before the arrow. A screen reader adds "Opens in your browser".

**Dot.** On the Help icon, at its top end: 8, `accent`, with a ring of 2 in `base`. From the moment a newer version is found until it is in, also while it loads, waits by itself, or a computer is open in either direction. It fades in with `quick` and doesn't move. A screen reader says "Help, update waiting". On the Mac, Tiptop's menu in the menu bar offers the update too. While a computer is open it only says "0.27.105 is here" or "0.27.105 is ready", grey, and can't be pressed. Nothing about it is ever shown over a session. The same dot is on the Controls icon while copied files wait to be saved, there with a ring in `raised` on the round button: "Controls, files to save".

**Help.** The app's icon, 72, its name in `heading`, "Your desktops at your fingertips" in `small`, `soft`. Then a group with the version, and one with Contact support, Privacy, Licences (where there are any) and Developer, "biskremer", always lowercase. Nothing is added to the links: no version, no device, no account. Not on the first pages, never in an open session.

**Group.** Rows on `panel`, corner 20, 16 inside at each side, a `line` between them and around them. Its name above in `small`, medium, `soft`.

**"…" of a device.** Everything that belongs to one of your own devices, also Change look and renaming. In the middle of the row it stands after the name, and the name stays centred. In the list it stands at the end of the line. The same menu in both, in the same order. Screen readers say "Change" and the name of the device.

**Another computer.** The last place in the row, after your own devices, with a wider gap before it. Same light and shadow. Its name is "Another computer". It has no "…". On phones and tablets "With the number it shows" stands below the name, then the main button "Connect". On computers there is no note, but the two buttons below. On phones its dot stands 10 further away and is a ring until it is in the middle. In the list it is the last line, 32 further down. Its picture is the globe.

**Two ways.** On computers that somebody may connect to, "Connect" and "Let someone connect" are two main buttons of the same weight. **Only here**, nowhere else in the app.

- **Side by side**, "Connect" first, 12 between them, 24 inside at each side, both as wide as the wider one. When they don't fit side by side with 24 left at both edges of the window, because it is narrow, the text is large or the language long, they stand one above the other, still equally wide, 12 between them. Words are never made smaller or cut.
- **The sign** before the words says which way it goes: a screen with an arrow out of it for "Connect", into it for "Let someone connect". 20 in the button, 10 before the words, line 1.7, in the colour of the words. It is our own drawing and the same everywhere. It grows with the text. Phones have "Connect" with the same sign.
- **On the next page** the same sign, 19, stands with the same words in the middle of the top row, `small`, `soft`, not to be pressed: while typing the number and waiting for them, and on "Allow these first" and "Your number". If there is no room beside "Cancel", the words go and the sign stays; a screen reader still says them.
- **From right to left** the order of the buttons changes, the sign stands at the right of its words, and the whole sign turns round, arrow and screen.

```svg
<!-- 24 x 24, no fill, round ends and corners. The screen, in both -->
<path d="M14 4.5H4.5a2 2 0 0 0-2 2v7.5a2 2 0 0 0 2 2H14M6 20h7M9.5 16v4"/>
<!-- Connect -->             <path d="M9 10.25h13M18.2 6.5l3.8 3.75-3.8 3.75"/>
<!-- Let someone connect --> <path d="M22 10.25H8.5M12.3 6.5l-3.8 3.75 3.8 3.75"/>
```

**Globe.** The picture of another computer, and only of that: a dark PC, and a glass globe that floats above the right end of its keyboard. The land is small copper points, the far side shines through, and the screen reflects it. Your own computer never has one, also not while you let someone connect. Everything is in `design/other-computer`: the pictures, the land and all numbers in `place.json`, and `globe.js`, the original that every app follows. Open `index.html` to try it.

- **Size.** The picture is 5 : 4. In the middle of the home page 570 wide, on phones 350; on the other pages 400, on phones 330, and 200 above a keyboard. Large text makes it smaller. From one page to the next it glides to its new place with `glide`.
- **Only the one in the middle moves.** Beside the middle, in the list and on the first page it is the still picture, `still.webp`. It stops while the window is hidden or covered, and while the app is in the background.
- **Movement.** It rises and sinks once in 6.4 s and turns to the east: 8 degrees a second at rest; while the number is typed 26, and 16 more for each digit; 190 while we wait for them. It changes speed softly, never at once. What it does is also said in words: it is decoration, and screen readers pass over it.
- **Light.** One point of light, and a warm light on the keys below. **The point never stands for a place**, and nothing may say or hint so: we don't know where the other computer is. It is always at the same spot of the globe, for everybody. The only thing it says: when they let you in, it stops in front.
- **Ready first.** All pictures are unpacked, and drawn once unseen, before the globe appears. Otherwise the way in stops for 0.2 s. Until then the still picture stands there.
- **From right to left** it stays as it is.

**The way in.** Starts when they allow it. The page says "Another computer", "Opening…", with "Cancel", until the last step.

| From | To | What |
|---|---|---|
| | 0 | It slows down until the light is in front, 1.1 to 2 s |
| 0 | 1.3 s | It moves before the screen and goes in. Its light leaves the keys |
| 0.8 | 1.65 s | Where it went in, the screen lights up and spreads |
| 1.35 | 2.25 s | The PC turns to face you |
| 1.8 | 2.6 s | `dive`: into the screen, the words fade. Then their picture |

- **Nobody waits for it.** As soon as the first picture of their screen is there, what is left before the dive goes 3 times as fast: about 2 s in all. Nothing is skipped.
- **Their picture isn't there yet:** the PC stays and faces you, and the spinner stands before "Opening…". The dive comes only with the picture.
- **Cancelled, refused or lost on the way:** it stops at once, and the next page shows the globe at rest.
- **Reduced motion:** the globe stands still, the light in front. The way in is one crossfade of 0.2 s, to the PC that faces you and then to their picture.

**Second pointer.** The picture of "Let someone connect": your own computer, as you chose it, with your own small pointer on its screen, and a second one that comes from outside. The globe is only ever the other computer, the second pointer only ever somebody else on yours; never both. Everything is in `design/second-pointer`: the pictures, the screen of each of the 36 computers in `place.json`, and `pointer.js`, the original that every app follows. Open `index.html` to try it in front of each of them; `wall.js` is only for that page.

- **Its shape is ours**, broad and thick, dark with an even copper rim, and a short, wide stub between two equal wings. Never the pointer of the Mac or of Windows, so that nobody takes it for the real one.
- **The screen is never black.** It shows the computer's own wallpaper, as everywhere else. If there is none to show, or it is switched off, it shows ours, `wall-mac`, on Windows too. It is 10 % darker here, and 40 % while the light is on, so that the light can be seen.
- **Size.** It weighs as much as the globe on "Connect". The picture is 520 wide, 300 on "Allow these first", 330 on the card with the question, and 480 when they are in. The device fills only about two thirds of its picture, so the empty edge above and below it may lie under its neighbours. The pointer is big: 0.86 of the height of the screen, but at least 0.2 and at most 0.37 of the picture's width. Your own stays small, about a quarter of that. Large text makes the picture smaller; under 90 it goes, the words never do.

| When | Where | How |
|---|---|---|
| "Your number" | Floats outside, at the right. Rises and sinks once in 6.4 s | Comes with `glide` |
| "Let them in?" | Touches the edge of the screen, a little light | `glide` |
| Allowed | On the screen, it lights up, and the light falls on the screen only | 0.6 s, the curve of `glide` |
| Ended, lost, 30 minutes, locked | Its light goes out and it leaves | `glide` |
| Not allowed, three tries, run out | Backs away and fades | `glide` |
| Wrong digits or no answer, the number still works | Back outside, it goes on waiting | `glide` |
| No number could be made, "Allow these first" | It never came: only your computer | |

- **Nobody waits for it.** The question can be answered at once. When it is allowed, **the bar with "Disconnect" is there from the first moment, above everything**, and the session begins in the same moment. Of the card only the picture stays. It grows to 480 where it stands, with the pointer, and the card with it. After 1.4 s it fades in 0.35 s: 1.75 s in all. Presses go through it to what lies below.
- **It says nothing that isn't also in words**, and nothing about who or where they are. Screen readers pass over it.
- **Reduced motion:** it stands still, and each change is one crossfade of 0.2 s.
- **Ready first**, and it stops while it is hidden, as the globe. From right to left it stays as it is, like every device.

**Row of the home list.** No ground and no lines. The device, its name, its state, "…". Pressed or under the mouse: `fill`, corner 20.

**Choice.** `fill`, corner 14, 4 inside; the chosen one `raised`, corner 10. If the words don't fit side by side, the choices stand one below the other, as wide as the row. Words are never made smaller or cut.

**Controls.** One panel for everything while a computer is open, behind one icon: two sliders. Width 300 with a mouse, 320 to touch, 580 in one row of tiles on a phone sideways. `panel`, corner 26, `lift`, 16 inside, 8 below its icon, at least 12 from the edge of the screen. From top to bottom: the name where no bar shows it, displays, choices and rows, tiles, "Leave" as the main button. Only what is above "Leave" scrolls. The picture behind it is not dimmed. A press outside, Esc or Back closes it, and never reaches the other computer.

**Displays.** Only while the other computer has two or more. The label "Displays", like the name of a group, in one line of 20 at the start edge; 8 below it one shape for each display, in their real places and sizes, together at most 96 high, 4 apart, in the middle. A shape is `fill`, corner 10, with a small still picture of that display, which fades in with `quick`; until then, or without one, the shape alone. The number in a round spot of 20, 5 from the lower left edges: `panel`, a `line` around it, `small`, semibold. The one that is shown has a line of 2 in `accent` inside its edge, then 1 in `panel`. If a shape would be too small to press, all stand in one row, equally big. On a phone sideways too: 76 wide, from four on 52, in a column before the choice, the label 4 above them. The shapes never turn round from right to left, because they show the real desk.

**Tile.** `fill`, corner 14, 8 apart, two side by side. Icon, then its name in `small`, medium, `text`; if needed a second line in `small`, `soft`. When something waits there, icon and words are `accent`. At 35 % while it can't be pressed.

**Round button.** Only over the picture of another computer. `raised`, solid, never faded, the sign in `text`, a `line` around it, `float`. 32 with a mouse, 36 to touch, with the usual room to press. It can be dragged along the top edge and stays there. With two or more displays it is a short pill with two signs, next display and Controls: 72 x 32 with a mouse, 88 x 36 to touch, upright on a phone sideways. It stays one thing and is dragged as one.

**Next display.** Two screens, one in front of the other, directly before the Controls icon, only with two or more displays. If the computer's name has no room in the middle of the bar then, it stands in the middle of what is left.

**Shortcuts.** The panel that shows while the shortcut key is held. `panel`, corner 26, a `line` around it, `lift`, 16 inside, in the middle, 28 above the lower edge, on phones 12 above the safe area. Groups with an upright `line` between them, 16 at each side: displays, files, view, "Leave". A tile is 104 high, at least 88 wide, corner 14, without a ground: sign 26, name in `small`, medium, the key in a cap of 24, corner 8, `fill`. Under the mouse it has `fill`, at 35 % it can't be pressed. Pressed, it is `accent` with sign and name in `panel` for 0.15 s, and the panel fades. Displays are pictures 92 high, corner 10, with their number in a cap; the one that is shown has a line of 2 in `accent` around it, 2 away. With less room the displays stand above the rest, then the tiles in rows of three.

**Tips.** What the fingers or the mouse do, over the picture: `base` at 35 %, no blur. Title, lines and main button on a card in the middle: `panel`, solid, corner 26, `float`, 24 inside. With less transparency or more contrast switched on: `base` at 94 %. Any press closes them. "Tips" in Controls shows them again. What scrolls there fades out itself, nothing is painted over the card.

**Field.** `fill`, corner 14, as high as the main button. With the keyboard in it: a 1.5 `accent` ring.

**PIN.** Six dots, 12 wide, 16 apart. On phones our own number keys, 88 x 52, 8 apart. They look the same while pressed.

**Sheet.** From the bottom, `panel`, corner 26, `lift`. "Done" at its end of the top line. While it is open, the top row of the page is gone.

**Message.** One thing went wrong or right. On the stage it takes the place of the state below the name, and in the list the place of the state in the row. Elsewhere it floats: `panel`, corner 20, `float`, away after 10 seconds or a press. With a screen reader only after a press.

**Dialog that asks "Are you sure?"** The system's own on Apple devices, our card on Android and Windows. On iPhone and iPad as an alert in the middle, never as a bubble. The button repeats the deed: "Remove", never "OK".

**Progress line.** 200 wide, 4 high, corner 2, `accent` on `fill`. Only where we know how far it is. What it does stands above it in `soft`.

**Installer, Windows.** One window, 480 x 560: a PC, "Tiptop", one button. The PC's screen lights up as Tiptop goes in, then it turns to face you and Tiptop opens. When something didn't work, the screen stays dark.

**Icons.** The system's own set, one weight: 18 with a mouse, 20 to touch. Devices are always rendered pictures, never drawn.

## States every screen has

| State | What shows |
|---|---|
| Empty | What to do next, as one sentence and one button |
| Waiting | Nothing for 1 second, then a small spinner and what we wait for: "Connecting…". Always with "Cancel". |
| Off or away | The device at 45 %, "Offline" |
| Failed | What happened, in at most 10 words, and a button that helps: "Try again" |
| No network | "No internet. Your network still works." Nothing that still works is blocked. |

"Touch ID to open…" shows only while the system really asks.

## Words

- Short, plain, in the present. A title has at most 6 words, a note at most 12. No "please", "error", "session", "host" or numbers nobody asked for.
- The same thing has the same name everywhere: computer, device, PIN, Open, Pair, Leave, Done, Cancel, Not now.
- "This Mac", "this PC", "this iPhone", "this phone". When we don't know what the other one is: "that computer".
- The question names the computer: "Touch ID to open Studio Mac", "PIN to open Studio Mac".
- Apostrophes and quotes are curly: ’ “ ”.

### Connecting without a login

The same words in every app. Nothing here ever says "help" or "support". "this Mac" is "this PC" on Windows. The name they gave stands between “ and ”.

| Where | Words |
|---|---|
| First page | "Connect to another computer", "With the number it shows". "Let someone connect", "To this Mac, once". "Or sign in for your own devices" |
| Home | "Another computer", "Connect", "Let someone connect"; on phones and tablets "With the number it shows" |
| Type the number | "Connect to another computer", "Type the number shown there.", "They see: Anna’s iPhone", "Change", "Connect" |
| It doesn't work | "That number doesn’t work. Ask them to say it again." "Too many tries. Try again in an hour." "Not possible right now. Try again later." "No internet" |
| Waiting for them | "Tell them these digits", "Waiting for them…" |
| On the way in | "Another computer", "Opening…" |
| While connected | "Waiting for the connection…", "They’re answering a question", "Leave" |
| Over, for the one who connected | "You weren’t let in", "Ask them for the number." "Disconnected", "It was ended on the other computer." "The connection was lost" or "30 minutes are over", "To go on, ask for a new number." Button "Done", link "Type a number", not after "Disconnected" |
| Allow, only on the Mac | "Allow these first", "They stay on afterwards, until you turn them off." "See this Mac", "Use mouse and keyboard", "Allow…", "Allowed", "Go on" |
| The number | "Your number", "Give it only to someone you know.", "Waiting for 10 minutes", "Copy", "Copied". After a wrong answer "Those digits were wrong. Nobody was let in." |
| No number | "No internet", "Connect this Mac to the internet first." "Too many numbers", "Try again in an hour." "Not possible right now", "Try again later." "One of your devices has this Mac open", "Leave it there first." Button "Try again" |
| The question | "Let them in?" "Somebody who calls themselves “Anna’s iPhone” wants to see and control this Mac." "Did a stranger call you? Then don’t allow it, also if they say they are your bank or Microsoft." "Type the six digits they tell you", "Allow", "Don’t allow" |
| The bar | "Somebody sees and controls this Mac: “Anna’s iPhone”", the time, "Disconnect". While the line is gone "Waiting for the connection…" |
| Over, on your computer | "Disconnected", "The connection was lost" or "30 minutes are over", "Nobody sees this Mac any more." "Disconnected", "This Mac was locked." Button "Done", link "Was something wrong?" for 10 minutes |
| Nobody came in | "Nobody was let in", "The number doesn’t work any more." "The number has run out", "Nobody connected within 10 minutes." "The number is off", "Three tries, and nobody was let in." Button "Done", link "New number" |
| Report | "Was something wrong?" "If you typed a password or saw your bank, call your bank." "Report tells us which app connected, its internet address, when and for how long. Not who you are." "Report", then "Thank you. We’ll look at it." |

"Allow" works only with all six digits. Enter never presses it. The bar can't be closed, covered or moved away.

## For everyone

- Large text: words wrap and the device gets smaller. The main button and the way out always stay visible.
- Screen readers: the title is a heading, a row is one element, a new state is said once.
- Right to left: use start and end, never left and right. The row of computers, "…" and "Done" change sides. Devices, codes, the PIN and the picture of the other computer do not. Names stand between direction marks.

## Same product, native habits

| | Mac | iPhone, iPad | Android | Windows |
|---|---|---|---|---|
| Way back | Esc, "Done" | "Done" | Back gesture, "Done" | Esc, "Done" |
| Asks for you | Touch ID | Face ID or Touch ID | Fingerprint, face | Windows Hello |
| Switch | the system's | the system's | ours, 48 x 28 | ours, 42 x 24 |
| Settings | pages side by side | one long page | one long page | pages side by side |
| Menu | the system's | the system's | the system's | ours, corner 14 |

The top row of the home page is the same everywhere, from start to end: List, Help, Settings. In the list, the first one leads back to the row of devices. On Windows it ends before the window's buttons. Light or dark is in Settings only, Change look is in the "…" of a device.

## What it is called in the code

| Here | `apps/apple` | `apps/android` | `apps/windows` |
|---|---|---|---|
| Colours | `Theme.soft` | `Theme.colors.soft` | `Theme.Soft` |
| Text, corners, space | `Theme.title`, `Theme.corner.card` | `Theme.title`, `Theme.corner.card` | `Theme.Title`, `Theme.Corner.Card` |
| Movement | `Theme.settle` | `Theme.settle()` | `Motion.Settle` |
| Buttons | `MainButton`, `LinkButton`, `QuietButton` | the same | `Ui.Primary`, `Ui.Link`, `Ui.Quiet` |
| Controls, tile, round button, tips | `Controls`, `Tile`, `RoundSign`, `Tips` | the same | `SessionControls`, tips in `SessionTips` |
| Displays, next display, shortcuts | `Displays`, `NextDisplay`, `Shortcuts` | the same | in `SessionControls` |
| The globe | `Globe` | the same | the same |
| The second pointer, the sign of the way | `SecondPointer`, `WaySign` | the same | the same |
| Card, group, row, choice | `Card`, `Panel`, `Row`, `Choice` | `Card`, `Panel`, `SettingRow`, `Choice` | `Ui.Card`, `Ui.Panel`, `Ui.Row`, `Ui.Choice` |

Corners are called `inner` 10, `field` 14, `group` 20, `card` 26. Space is `s4` to `s48`. A bare number for a text size, corner or shadow in a screen is a mistake. The measures of the stage, the list and the pictures of the devices belong to those views.
