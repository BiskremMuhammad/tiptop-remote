'use strict'
/* Releasing for the Mac: the button, the finger, and how it stands. The server says what waits. Whether the yes is right, the job in the update repository decides. */

/** What the server last said: off, nothing, ready, going, out or failed, and which version that is about. */
let releasing = null
/** What is said below the button after a press, and whether the finger is being asked for. */
let pressed = {}

async function lookRelease() {
  try {
    releasing = await ask('release')
  } catch (error) {
    if (error.message === 'out') throw error
    // What was known stays. The server looks again before anything is signed.
    releasing ??= { state: 'unknown' }
  }
}
const isGoing = () => shown === 'releases' && releasing?.state === 'going'
/** Once it is out, the version that everybody gets is known before the next look at the lists. */
const outNow = everybody => releasing?.state === 'out' && !(everybody?.build >= releasing.version.build) ? releasing.version : everybody

function release(me, id, now) {
  const says = words => [el('p', { class: 'soft' }, words)]
  const stands = (words, note, spins) => [el('p', { class: 'state', role: 'status' }, spins && el('span', { class: 'spin', 'aria-hidden': true }), words), el('p', { class: 'soft' }, note)]
  if (id === 'windows') return says('Windows goes out by hand, at Microsoft.')
  if (id !== 'mac') return says(now.testers ? `Releasing from here doesn’t work yet. It goes out by hand, at ${PLATFORMS[id].store}.` : 'Nothing to release yet.')
  if (releasing?.state === 'off') return releaseOnMac(me, now)
  if (!releasing || releasing.state === 'unknown' || !now.testers || !now.all) return says('We can’t see the versions right now.')
  const { state, version } = releasing
  if (state === 'going') return stands('Going out', 'It takes a few minutes. You can close this page.', true)
  if (state === 'out') return stands('Out for everybody', 'Each Mac updates by itself.')
  if (state === 'nothing') return says(signerIs() === 'stopped' ? 'The signer has stopped. No new version goes out.' : now.canRelease ? now.testers + ' isn’t ready to go out yet.' : now.hasNewest || !board.new[0] ? 'Everybody has what the testers have.' : plain(board.new[0].version) + ' isn’t with the testers yet.')
  if (me.role !== 'super') return says('Only super admins release.')
  if (!me.releaseKey) return [el('p', { class: 'soft' }, 'You need a passkey for releasing first.'), el('a', { class: 'link', href: '#/you/release' }, 'Make one')]
  const one = el('button', { type: 'button', class: 'main', disabled: Boolean(pressed.asks) }, state === 'failed' ? 'Try again' : 'Release to everybody')
  one.onclick = () => pressRelease(version)
  const note = pressed.words ? pressed : state === 'failed' ? { words: `It didn’t go out. Nobody got ${version.name}.`, isBad: true } : {}
  return [one, el('p', { class: 'said' + (note.isBad ? '' : ' calm'), role: 'status' }, note.words || '')]
}
/** One press, one finger. $version is what the page showed: if another one waits by now, the server says no. */
async function pressRelease(version) {
  if (pressed.asks) return
  pressed = { asks: true, words: 'Confirm to release ' + version.name }
  draw()
  try {
    await ask('release', await usePasskey(await ask('release/ask', { id: version.id })))
    pressed = {}
    releasing = { state: 'going', version }
  } catch (error) {
    pressed = { isBad: true, words: error.name === 'NotAllowedError' ? 'Not released. It wasn’t confirmed.' : 'Not released. ' + reason(error) }
    if (error.message === 'out') return show()
  }
  // Also after a no: it may have been because something else waits by now.
  await look()
  main.querySelector('.act .main')?.focus({ preventScroll: true })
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
