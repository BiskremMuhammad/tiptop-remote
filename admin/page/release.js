'use strict'
/* Releasing: the button, the finger, and how it stands, the same for each platform that has our own updates. The server says what waits. Whether the yes is right, the job in the update repository decides. */

/** What the server last said, by platform: how it stands, and which version that is about. Empty before the first answer. */
let releases = {}
/** What is said below the button after a press, for which platform, and whether the finger is being asked for. */
let pressed = {}
/** What stands there. A line about an older press goes when this changes. */
const about = id => [releases[id]?.state, releases[id]?.version?.id].join()

async function lookRelease() {
  try {
    const all = await ask('release')
    // What was known stays. The server looks again before anything is signed.
    for (const id of Object.keys(all)) if (all[id].state !== 'unknown' || !releases[id]) releases[id] = all[id]
    if (pressed.about && pressed.about !== about(pressed.id)) pressed = {}
  } catch (error) {
    if (error.message === 'out') throw error
  }
}
const isMoving = () => shown === 'releases' && Object.values(releases).some(one => ['going', 'holding', 'takingBack', 'busy'].includes(one.state))
/** What is about an older version than the testers' says nothing about the newest. */
const isOld = id => id === 'mac' && releases.mac?.version && board?.testers?.build > releases.mac.version.build
const standing = id => isOld(id) && !releases[id].canHold && ['out', 'held', 'back', 'going'].includes(releases[id].state) ? 'nothing' : releases[id]?.state

/* Two rare things are only done in the signer's own window on the owner's Mac: lifting a Stop, and the yes to a build that changes how releases are made. */
const SIGNER = 'http://localhost:47201/?window'
// An iPad calls itself a Mac, but has fingers.
const isMac = /^Mac/.test(navigator.platform) && !navigator.maxTouchPoints
const STOPPED = 'No new version goes out. Only the Mac can allow it again.'
/** Only after a press by a person. It tells that window nothing, and the window decides everything itself. Whether it came up, this page can't see. */
function onThisMac() {
  if (!isMac) return []
  const one = el('button', { type: 'button', class: 'link quietly' }, 'Open on this Mac')
  one.onclick = () => {
    window.open(SIGNER, '_blank', 'popup,noopener,noreferrer,width=420,height=600')
    if (!one.nextSibling) one.after(el('p', { class: 'said opened' }, 'Nothing opened? It only works on the Mac that signs.'))
    sayAloud()
  }
  return [one]
}
/** The build that waits for that yes: the signer asked about it, and nobody has one as new. None when we don't know. */
function waitsOnMac() {
  const { signer, testers, everybody } = board || {}, asked = signer?.asked
  return asked && testers && everybody && asked.build > Math.max(testers.build, everybody.build) && signerIs() === 'awake' ? asked : undefined
}

function release(me, id, now) {
  const all = releaseNow(me, id, now), state = standing(id), asked = id === 'mac' && waitsOnMac()
  if (me.role !== 'super' || ['going', 'holding', 'takingBack', 'busy'].includes(state)) return all
  const isStopped = state === 'out' && signerIs() === 'stopped'
  // With something to press there, these are one line below it. Otherwise they are what there is to say.
  const states = (words, note) => [el('p', { class: 'state' }, words), el('p', { class: 'soft' }, note), ...onThisMac()]
  const isAlone = ['nothing', 'held', 'back'].includes(state) || state === 'out' && !releases[id].canHold
  if (isAlone && isStopped) return states('Stopped', STOPPED)
  if (isAlone && asked) return states('Needs the Mac', `${asked.name} changes how releases are made.`)
  const words = isStopped ? 'New versions are stopped. Only the Mac can allow them again.' : asked && `${asked.name} needs a yes on the Mac.`
  return words ? [...all, el('p', { class: 'soft rarely' }, words), ...onThisMac()] : all
}
function releaseNow(me, id, now) {
  const says = words => [el('p', { class: 'soft' }, words)]
  const stands = (words, note, spins) => [el('p', { class: 'state' }, spins && el('span', { class: 'spin', 'aria-hidden': true }), words), el('p', { class: 'soft' }, note)]
  const quietly = (words, work) => { const one = el('button', { type: 'button', class: 'link quietly' }, words); one.onclick = work; return one }
  const { store, updates } = PLATFORMS[id], it = releases[id]
  if (store) return says(now.testers ? `Releasing from here doesn’t work yet. It goes out by hand, at ${store}.` : 'Nothing to release yet.')
  if (it?.state === 'off') return says('Releasing from here doesn’t work yet.')
  if (!it || it.state === 'unknown' || id === 'mac' && (!now.testers || !now.all)) return says('We can’t see the versions right now.')
  const state = standing(id), { version, canHold, holdFailed, hasMail } = it, isSuper = me.role === 'super'
  const mail = hasMail ? ' GitHub’s mail says why.' : ''
  const line = ({ words = '', isBad } = {}) => el('p', { class: 'said' + (isBad ? ' bad' : '') }, words)
  const notHeld = holdFailed && { isBad: true, words: (state === 'out' ? 'It wasn’t taken back.' : 'It isn’t held.') + mail }
  const mine = pressed.id === id ? pressed : {}
  const said = mine.words && state !== 'out' ? mine : notHeld
  if (state === 'going') return stands('Going out', 'It takes a few minutes. You can close this page.', true)
  if (state === 'holding' || state === 'takingBack') return stands(state === 'holding' ? 'Holding' : 'Taking it back', 'It takes a few minutes. You can close this page.', true)
  if (state === 'busy') return stands('Working', 'It takes a few minutes. You can close this page.', true)
  if (state === 'stopped' || signerIs() === 'stopped' && state !== 'out') return [...stands('Stopped', isSuper ? STOPPED : 'No new version goes out.'), ...(isSuper ? onThisMac() : [])]
  if (state === 'out') return [...stands('Out for everybody', updates), said && line(said), canHold && isSuper && quietly('Take back…', () => askBack(id, version))].filter(Boolean)
  if (state === 'held') return stands('Held', 'Testers keep it. The next version can go out.')
  if (state === 'back') return stands('Taken back', 'Whoever has it keeps it. The next version can go out.')
  if (state === 'nothing') return now.testers ? [] : says('Nothing to release yet.')
  if (!isSuper) return says('Only super admins release.')
  if (!me.releaseKey) return stands('Not set up yet', 'Releasing is set up on the Mac first.')
  const one = el('button', { type: 'button', class: 'main', disabled: Boolean(pressed.asks) }, state === 'failed' ? 'Try again' : 'Release to everybody')
  one.onclick = () => pressRelease(id, version)
  const note = said || state === 'failed' && { words: 'It didn’t go out.' + mail, isBad: true }
  return [changesIn(it), one, note && line(note), !mine.asks && quietly('Hold…', () => askHold(id, version))].filter(Boolean)
}
/** The files that decide how releases are made, as far as they are different from everybody's version. The owner can read them before the press. */
function changesIn({ changed, changes }) {
  if (!changed) return null
  const more = changed - changes.length
  return el('details', { class: 'how' }, el('summary', {}, changed === 1 ? 'How releases are made changed in 1 file' : `How releases are made changed in ${changed} files`),
    el('ul', {}, ...changes.map(one => el('li', {}, one)), more > 0 && el('li', {}, `and ${more} more`)))
}
/** One press, one finger. $version is what the page showed: if another one waits by now, the server says no. */
async function pressRelease(id, version) {
  if (pressed.asks) return
  pressed = { id, asks: true, words: 'Confirm to release ' + version.name }
  draw()
  try {
    await ask('release', await usePasskey(await ask('release/ask', { for: id, id: version.id })))
    pressed = {}
    releases[id] = { state: 'going', version, everybody: releases[id].everybody }
  } catch (error) {
    pressed = { id, isBad: true, words: error.name === 'NotAllowedError' ? 'Not released. It wasn’t confirmed.' : error.message === 'github' ? 'GitHub can’t be reached. Nothing went out.' : error.message === 'no' ? 'Not released. Press again.' : 'Not released. ' + reason(error) }
    if (error.message === 'out') return show()
  }
  // Also after a no: it may have been because something else waits by now.
  await look()
  if (pressed.isBad) pressed.about = about(id)
  main.querySelector('.act .main')?.focus({ preventScroll: true })
}

/** Hold and Take back are one thing for the server: before it goes out, and after. They can't be undone, so the keyboard starts on Cancel. */
function askToHold(id, version, words, note, yes) {
  const no = closer('Cancel')
  asking(el('h2', {}, words), el('p', {}, note), el('div', { class: 'end' }, said(), doing(yes, async () => {
    await ask('release/hold', { for: id, id: version.id })
    pressed = {}
    releases[id] = { ...releases[id], state: releases[id].state === 'out' ? 'takingBack' : 'holding' }
    closeCard()
    await look()
  }), no))
  no.focus()
}
const askHold = (id, version) => askToHold(id, version, `Hold ${version.name}?`, 'It never goes to everybody. Testers keep it.', 'Hold')
const askBack = (id, version) => askToHold(id, version, `Take ${version.name} back?`, (id === 'mac' ? 'New downloads get the version from before again.' : 'New downloads don’t get it any more.') + ' Whoever has it keeps it.', 'Take back')

/** A screen reader hears each change. The place for it stays, because what is new itself is often not read. */
function sayAloud() {
  const words = shown === 'releases' ? [...main.querySelectorAll('.act .state, .act .said')].map(one => one.textContent).join(' ') : ''
  const aloud = document.getElementById('aloud')
  if (aloud.textContent !== words) aloud.textContent = words
}

/** The two versions above the button, while one goes over to the other. */
function crossing(now, id) {
  const state = standing(id)
  if (state === 'going' && now.all) return { ...now, all: releases[id].version.name, allNote: 'Before: ' + now.all, crosses: 'arrives' }
  return ['held', 'back'].includes(state) ? { ...now, crosses: 'held' } : now
}

/** On "Your sign-in": the passkey that is only for releasing. The setup on the Mac sends the owner here. */
function releaseKey(me) {
  const key = me.releaseKey
  if (me.role !== 'super') return null
  const add = act({ what: 'addReleaseKey' }, async question => {
    await makePasskey(question, 'releasekey')
    await show()
    if (who?.releaseKey) lineCard(who.releaseKey)
  })
  if (!key) return part('Only for releasing', null, row('Release to everybody', 'Made during the setup on the Mac', button('Make one', add)))
  return part('Only for releasing', null,
    row('Release to everybody', `${key.name}, since ${when(key.made)}`, button('Remove', () => sure('Remove the release passkey?', [['You can’t release from here any more', 'A new one needs the setup on the Mac again'], ['Is the device lost?', 'Then run the setup on the Mac too. Only that shuts it out everywhere']], 'Remove', { what: 'removeReleaseKey' }))),
    // Nobody needs it after the setup.
    (!me.isReleaseSetUp || wanted()[1] === 'release') && row('Line for the setup', 'Only for your Mac', button('Show', () => lineCard(key))))
}
/** The page's address goes along: the signer and the job have to know it, and it stands in no file of ours. */
function lineCard({ key }) {
  const line = `${location.origin} ${key}`
  const copy = doing('Copy', async () => {
    try {
      await navigator.clipboard.writeText(line)
    } catch { throw Object.assign(new Error(), { why: 'Copying didn’t work. Select the line.' }) }
    copy.textContent = 'Copied'
  })
  asking(el('h2', {}, 'Copy this to your Mac'), el('p', {}, 'Paste it in Terminal, where the setup waits.'), el('code', { class: 'whole' }, line), el('div', { class: 'end' }, said(), copy, closer('Done')))
}
