'use strict'
/* "Only for releasing" on "Your sign-in": up to three passkeys, and which of them can really release. That is the job's word in the update repository, never this page's. */

/** What the server last said about them: which ones count, and which were used for a release. Null before the first answer. */
let counting = null
const MOST = 3
/** How the setup on the Mac names a passkey, next to its name. */
const ending = key => key.key.replace(/=+$/, '').slice(-8)
/** One waits for the Mac. Then the page looks more often. */
const isWaiting = () => shown === 'you' && counting?.state === 'list' && Object.values(counting.keys).includes('notYet')

async function lookReleasers() {
  if (who?.role !== 'super' || !who.releaseKeys?.length) return void (counting = null)
  const now = await ask('releasekeys').catch(error => { if (error.message === 'out') throw error; return { state: 'unknown' } })
  // Somebody types a name right now, and drawing again would take it away.
  if (naming === null) counting = now
}

/** How one stands: 'counts', 'notYet', 'gone', or nothing while nobody can say. */
const standsAs = key => counting?.keys?.[key.id]

function releaseKeys(me) {
  if (me.role !== 'super') return null
  const keys = me.releaseKeys || [], { state, others } = counting || {}
  const add = act({ what: 'addReleaseKey' }, async question => {
    const { id } = await makePasskey(question, 'releasekey')
    await show()
    nameCard(id, async () => {
      await lookReleasers()
      draw()
      const key = who.releaseKeys.find(one => one.id === id)
      if (key) lineCard(key)
    })
  })
  if (!keys.length) return part('Only for releasing', null, row('Release to everybody', 'Made during the setup on the Mac', button('Make one', add)))
  const canAdd = me.isReleaseSetUp && state === 'list' && keys.length < MOST
  return part('Only for releasing', canAdd ? button('Make one', add) : keys.length >= MOST && el('span', { class: 'soft small' }, 'Three at most'),
    ...keys.map(key => releaserRow(me, key, keys)),
    others > 0 && row(others === 1 ? 'One more can release' : others + ' more can release', 'Not on this page. Your Mac can take it away.'),
    state === 'one' && row('Want another one?', 'The signer on your Mac needs its update first.'),
    // Nobody needs it after the setup.
    ...(!me.isReleaseSetUp || wanted()[1] === 'release' ? keys.map(key => row('Line for the setup', keys.length > 1 ? `For “${key.name}”` : 'Only for your Mac', button('Show', () => lineCard(key)))) : []))
}

function releaserRow(me, key, keys) {
  const stands = standsAs(key), { state, released = [] } = counting || {}, working = keys.filter(one => standsAs(one) === 'counts')
  const isLast = stands === 'counts' && working.length === 1
  const isKnown = !me.isReleaseSetUp || state === 'off' || stands
  // The oldest one has been there all the time. A later one has shown nothing until somebody releases with it.
  const isNew = stands === 'counts' && key !== working[0] && !released.includes(key.id)
  const [word, kind, note] = {
    counts: ['Can release', '', isLast ? 'It is the only one that can release.' + (state === 'list' ? ' Is the device lost? Make another one, add it on your Mac, then take this one away there.' : '') : isNew && 'It shows that it works at your next release. Keep the other one until then.'],
    notYet: ['Can’t release yet', 'bad', state === 'one' ? 'The signer on your Mac needs its update first.' : 'Next: add it on your Mac.'],
    gone: ['Can’t release any more', 'bad', 'It was taken away on your Mac. Remove it here too.'],
  }[stands] || (state === 'unknown' ? ['Not known right now', 'away', 'GitHub doesn’t say which ones can release.'] : [])
  return keyRow(key, isKnown && !isLast && (() => removeCard(me, key, stands)), {
    first: stands === 'notYet' && state === 'list' && button('Show how', () => lineCard(key)), more: word && [el('span', { class: 'stands' }, dot(word, kind)), note && el('small', {}, note)],
  })
}

/** A lost device may hold that one too, and be signed in. */
const SIGN_OUT = 'Remove its passkey for signing in here too, and sign it out.'
function removeCard(me, key, stands) {
  const rows = !me.isReleaseSetUp || counting?.state === 'off' ? [['You can’t release from here any more', 'A new one needs the setup on the Mac again'], ['Is the device lost?', 'Then run the setup on the Mac too. Only that shuts it out everywhere. ' + SIGN_OUT]]
    : stands === 'counts' ? [['This only takes it off this page', `To shut it out, start the setup on your Mac with “releasing remove”. There it ends in ${ending(key)}`], ['Is the device lost?', 'Then do that on your Mac right away. ' + SIGN_OUT]]
      : [['It can’t release', 'So nothing else changes']]
  sure(`Remove “${key.name}”?`, rows, 'Remove', { what: 'removeReleaseKey', id: key.id })
}

/** The page's address goes along: the signer and the job have to know it, and it stands in no file of ours. */
function lineCard(key) {
  const line = `${location.origin} ${key.key}`
  const copy = doing('Copy', async () => {
    try {
      await navigator.clipboard.writeText(line)
    } catch { throw Object.assign(new Error(), { why: 'Copying didn’t work. Select the line.' }) }
    copy.textContent = 'Copied'
  })
  // The first one is pasted into the setup that waits. Each later one has a start of its own.
  const isMore = who.isReleaseSetUp && counting?.state !== 'one' && standsAs(key) !== 'counts'
  asking(el('h2', {}, isMore ? `Add “${key.name}” on your Mac` : 'Copy this to your Mac'),
    el('p', {}, isMore ? 'Start the setup there with “releasing add”. Paste this when it asks.' : 'Paste it in Terminal, where the setup waits.'),
    el('code', { class: 'whole' }, line), isMore && el('p', { class: 'small' }, 'Open this page on your Mac to copy it there.'), el('div', { class: 'end' }, said(), copy, closer('Done')))
}
