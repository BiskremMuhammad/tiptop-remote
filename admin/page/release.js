'use strict'
/* Releasing for the Mac: the button, the finger, and how it stands. The server says what waits. Whether the yes is right, the job in the update repository decides. */

/** What the server last said: off, nothing, ready, going, out or failed, and which version that is about. */
let releasing = null
/** What is said below the button after a press, and whether the finger is being asked for. */
let pressed = {}
/** What stands there. A line about an older press goes when this changes. */
const about = () => [releasing?.state, releasing?.version?.id].join()

async function lookRelease() {
  try {
    releasing = await ask('release')
    if (pressed.about && pressed.about !== about()) pressed = {}
  } catch (error) {
    if (error.message === 'out') throw error
    // What was known stays. The server looks again before anything is signed.
    releasing ??= { state: 'unknown' }
  }
}
const isMoving = () => shown === 'releases' && ['going', 'holding', 'takingBack', 'busy'].includes(releasing?.state)
/** What is about an older version than the testers' says nothing about the newest. */
const isOld = () => releasing?.version && board?.testers?.build > releasing.version.build
const standing = () => isOld() && !releasing.canHold && ['out', 'held', 'back', 'going'].includes(releasing.state) ? 'nothing' : releasing?.state

function release(me, id, now) {
  const says = words => [el('p', { class: 'soft' }, words)]
  const stands = (words, note, spins) => [el('p', { class: 'state' }, spins && el('span', { class: 'spin', 'aria-hidden': true }), words), el('p', { class: 'soft' }, note)]
  const quietly = (words, work) => { const one = el('button', { type: 'button', class: 'link quietly' }, words); one.onclick = work; return one }
  if (id === 'windows') return says('Windows goes out by hand, at Microsoft.')
  if (id !== 'mac') return says(now.testers ? `Releasing from here doesn’t work yet. It goes out by hand, at ${PLATFORMS[id].store}.` : 'Nothing to release yet.')
  if (releasing?.state === 'off') return releaseOnMac(me, now)
  if (!releasing || releasing.state === 'unknown' || !now.testers || !now.all) return says('We can’t see the versions right now.')
  const state = standing(), { version, canHold, holdFailed, hasMail } = releasing, isSuper = me.role === 'super'
  const mail = hasMail ? ' GitHub’s mail says why.' : ''
  const line = ({ words = '', isBad } = {}) => el('p', { class: 'said' + (isBad ? ' bad' : '') }, words)
  const notHeld = holdFailed && { isBad: true, words: (state === 'out' ? 'It wasn’t taken back.' : 'It isn’t held.') + mail }
  const said = pressed.words && state !== 'out' ? pressed : notHeld
  if (state === 'going') return stands('Going out', 'It takes a few minutes. You can close this page.', true)
  if (state === 'holding' || state === 'takingBack') return stands(state === 'holding' ? 'Holding' : 'Taking it back', 'It takes a few minutes. You can close this page.', true)
  if (state === 'busy') return stands('Working', 'It takes a few minutes. You can close this page.', true)
  if (signerIs() === 'stopped' && state !== 'out') return stands('Stopped', 'No new version goes out. Allow it again on your Mac.')
  if (state === 'out') return [...stands('Out for everybody', 'Each Mac updates by itself.'), said && line(said), canHold && isSuper && quietly('Take back…', () => askBack(version))].filter(Boolean)
  if (state === 'held') return stands('Held', 'Testers keep it. The next version can go out.')
  if (state === 'back') return stands('Taken back', 'Whoever has it keeps it. The next version can go out.')
  if (state === 'nothing') return []
  if (!isSuper) return says('Only super admins release.')
  if (!me.releaseKey) return [el('p', { class: 'soft' }, 'You need a passkey for releasing first.'), el('a', { class: 'link', href: '#/you/release' }, 'Make one')]
  const one = el('button', { type: 'button', class: 'main', disabled: Boolean(pressed.asks) }, state === 'failed' ? 'Try again' : 'Release to everybody')
  one.onclick = () => pressRelease(version)
  const note = said || state === 'failed' && { words: 'It didn’t go out.' + mail, isBad: true }
  return [one, note && line(note), !pressed.asks && quietly('Hold…', () => askHold(version))].filter(Boolean)
}
/** One press, one finger. $version is what the page showed: if another one waits by now, the server says no. */
async function pressRelease(version) {
  if (pressed.asks) return
  pressed = { asks: true, words: 'Confirm to release ' + version.name }
  draw()
  try {
    await ask('release', await usePasskey(await ask('release/ask', { id: version.id })))
    pressed = {}
    releasing = { state: 'going', version, everybody: releasing.everybody }
  } catch (error) {
    pressed = { isBad: true, words: error.name === 'NotAllowedError' ? 'Not released. It wasn’t confirmed.' : error.message === 'github' ? 'GitHub can’t be reached. Nothing went out.' : 'Not released. ' + reason(error) }
    if (error.message === 'out') return show()
  }
  // Also after a no: it may have been because something else waits by now.
  await look()
  if (pressed.isBad) pressed.about = about()
  main.querySelector('.act .main')?.focus({ preventScroll: true })
}

/** Hold and Take back are one thing for the server: before it goes out, and after. They can't be undone, so the keyboard starts on Cancel. */
function askToHold(words, note, yes, version) {
  const no = closer('Cancel')
  asking(el('h2', {}, words), el('p', {}, note), el('div', { class: 'end' }, said(), doing(yes, async () => {
    await ask('release/hold', { id: version.id })
    pressed = {}
    releasing = { ...releasing, state: releasing.state === 'out' ? 'takingBack' : 'holding' }
    closeCard()
    await look()
  }), no))
  no.focus()
}
const askHold = version => askToHold(`Hold ${version.name}?`, 'It never goes to everybody. Testers keep it.', 'Hold', version)
const askBack = version => askToHold(`Take ${version.name} back?`, 'New downloads get the version from before again. Whoever has it keeps it.', 'Take back', version)

/** A screen reader hears each change. The place for it stays, because what is new itself is often not read. */
function sayAloud() {
  const words = shown === 'releases' ? [...main.querySelectorAll('.act .state, .act .said')].map(one => one.textContent).join(' ') : ''
  const aloud = document.getElementById('aloud')
  if (aloud.textContent !== words) aloud.textContent = words
}

/** The two versions above the button, while one goes over to the other. */
function crossing(now) {
  const state = standing()
  if (state === 'going' && now.all) return { ...now, all: releasing.version.name, allNote: 'Before: ' + now.all, crosses: 'arrives' }
  return ['held', 'back'].includes(state) ? { ...now, crosses: 'held' } : now
}

/** On "Your sign-in": the passkey that is only for releasing. The setup on the Mac leads here, and takes the line with it. */
function releaseKey(me) {
  const key = me.releaseKey
  if (me.role !== 'super' || !key && wanted()[1] !== 'release') return null
  const add = act({ what: 'addReleaseKey' }, async question => { await makePasskey(question, 'releasekey'); await show() })
  return part('Only for releasing', null, ...(key ? [row(key.name, 'Since ' + when(key.made), button('Remove', () => sure('Remove the release passkey?', [['Nobody can release with it any more', 'A new one needs the setup on the Mac again']], 'Remove', { what: 'removeReleaseKey' }))),
    row('For the setup', 'The public half. It’s no secret.', button('Show', () => asking(el('h2', {}, 'For the setup on your Mac'), el('code', {}, key.key), el('div', { class: 'end' }, said(), copying(key.key, 'main', 'Copy'), closer('Done')))))]
    : [row('No passkey yet', 'It asks for your finger twice', button('Make one', add))]))
}

/* Until the setup ran: the signer's own window on the owner's Mac. Goes with the next change after it. */

/** Everything that counts happens there: it says what goes out, asks for the finger and decides. This page tells it nothing. */
const SIGNER = 'http://localhost:47201/?window'
// An iPad calls itself a Mac, but has fingers.
const isMac = /^Mac/.test(navigator.platform) && !navigator.maxTouchPoints

function releaseOnMac(me, now) {
  const says = words => [el('p', { class: 'soft' }, words)]
  if (!now.testers || !now.all) return says('We can’t see the versions right now.')
  if (!now.canRelease) return says(now.hasNewest || !board.new[0] ? 'Everybody has what the testers have.' : plain(board.new[0].version) + ' isn’t with the testers yet.')
  if (me.role !== 'super') return says('Only super admins release.')
  const one = el('button', { type: 'button', class: 'main' }, 'Release…')
  one.onclick = () => askRelease(now)
  return [one]
}
/** Only after a press by a person. */
function signerWindow() {
  window.open(SIGNER, '_blank', 'popup,noopener,noreferrer,width=420,height=600')
  openCard(el('div', { class: 'ask' }, el('h2', {}, 'Go on in the small window'), el('p', {}, 'Nothing opened? Release from your Mac.'), el('div', { class: 'end' }, closer('Done', 'main'))))
}
function askRelease(now) {
  if (!isMac) return openCard(el('div', { class: 'ask' }, device('mac', 120), el('h2', {}, 'Release on your Mac'), el('p', {}, 'Open this page there. It asks for Touch ID.'), el('div', { class: 'end' }, closer('Done', 'main'))))
  const step = (number, words, note) => row(words, note, null, el('span', { class: 'n' }, number))
  const start = el('button', { type: 'button', class: 'main' }, 'Continue')
  start.onclick = signerWindow
  openCard(el('div', { class: 'ask' }, device('mac', 120), el('h2', {}, `Release ${now.testers} to everybody?`), el('p', {}, 'Mac, build ' + now.build),
    el('div', { class: 'group' }, step('1', 'You say yes', 'With Touch ID, in a small window on your Mac'), step('2', 'Your Mac checks and signs it', 'It says no when something is still open'), step('3', 'Everybody gets it', 'Their Macs update by themselves')),
    el('div', { class: 'end' }, start, closer('Not now'))))
}
