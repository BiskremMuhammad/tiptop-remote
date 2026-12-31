'use strict'
/* The page "Testers". It uses the parts of admin.js, which comes after it. */

/** The first Mac build that knows the link from an invitation. */
const KNOWS_LINK = 1756
const STORES = {
  iphone: { name: 'App Store Connect', whose: 'Apple', at: 'https://appstoreconnect.apple.com/', add: 'By hand: add them at App Store Connect, to the team and then to TestFlight’s internal group. Apple writes to them.', leave: 'By hand: take them out of the team at App Store Connect.' },
  android: { name: 'Google Play', whose: 'Google', at: 'https://play.google.com/console/', add: 'By hand: add the address to the internal test at Google Play. Then send them the link from there.', leave: 'By hand: take the address out of the internal test at Google Play.' },
}
const TESTED = ['mac', 'iphone', 'android']
const isGone = one => Object.values(one.on).every(({ state }) => state === 'leaving')

function drawTesters() {
  if (!own) return noAnswer()
  const add = el('button', { type: 'button', class: 'main' }, 'Add tester')
  add.onclick = askTester
  const cell = (one, id) => {
    const state = one.on[id]?.state
    const says = !state ? el('span', { class: 'soft', role: 'img', 'aria-label': 'No' }, '–') : id === 'mac' && state !== 'done' ? el('span', { class: 'dot away' }, 'Waits', el('span', { class: 'wide' }, 'for the signer'))
      : state === 'done' ? (id === 'mac' ? dot('Invited', 'away') : dot('Added')) : dot(state === 'wanted' ? 'To do' : 'Take off', 'bad')
    return el('td', { 'data-of': id === 'iphone' ? 'iPhone' : PLATFORMS[id].name }, says)
  }
  const all = own.testers
  return [el('div', { class: 'head' }, el('div', {}, el('h1', { tabIndex: -1 }, 'Testers'), el('p', {}, 'They get each new version first.')), add),
    el('div', { class: 'group' }, all.length ? el('table', { class: 'testers' }, el('thead', {}, el('tr', {}, el('th', {}, all.length === 1 ? '1 person' : all.length + ' people'), ...TESTED.map(id => el('th', { scope: 'col' }, picture(id), PLATFORMS[id].name)))),
      el('tbody', {}, ...all.map(one => {
        const who = el('button', { type: 'button', class: 'who' }, face(one.email), el('span', {}, el('b', {}, one.email), el('small', {}, isGone(one) ? 'Removed, not off everywhere yet' : 'Since ' + when(one.made))))
        who.onclick = () => testerCard(one)
        return el('tr', {}, el('td', {}, who), ...TESTED.map(id => cell(one, id)))
      }))) : row(el('span', { class: 'soft' }, 'Nobody yet'))),
    el('p', { class: 'soft small under' }, 'Whoever was added at Apple or Google without this page isn’t in the list. Windows has no test version yet.')]
}
const picture = id => el('img', { src: `/img/${id}.webp`, alt: '', width: SIZES[id][0], height: SIZES[id][1] })

/** Gives back the choice, and a way to ask what is pressed. */
function tiles(chosen, changed) {
  const on = new Set(chosen)
  return [el('div', { class: 'tiles', role: 'group', 'aria-label': 'Platforms' }, ...TESTED.map(id => {
    const one = el('button', { type: 'button', 'aria-pressed': on.has(id) }, picture(id), PLATFORMS[id].name)
    one.onclick = () => {
      on.has(id) ? on.delete(id) : on.add(id)
      one.setAttribute('aria-pressed', on.has(id))
      changed()
    }
    return one
  })), () => TESTED.filter(id => on.has(id))]
}
/** Shows what is left to do for them, if there is something. */
const thenTester = email => async () => {
  await show()
  const one = own?.testers?.find(other => other.email === email)
  if (one && Object.values(one.on).some(({ state }) => state !== 'done')) testerCard(one)
  else closeCard()
}

function askTester() {
  const field = el('input', { class: 'field', type: 'email', autocomplete: 'off', placeholder: 'name@example.com' })
  const check = () => { send.disabled = !(field.value.trim() && field.checkValidity() && on().length) }
  const [choice, on] = tiles([], check)
  const send = doing('Add', () => {
    const email = field.value.trim().toLowerCase()
    return act({ what: 'addTester', email, on: on() }, thenTester(email))()
  })
  field.oninput = check
  field.onkeydown = event => { if (event.key === 'Enter' && !send.disabled) send.click() }
  send.disabled = true
  asking(el('h2', {}, 'Add a tester'), !own.isOpen && el('p', { class: 'small' }, 'For now only the first super admins. Others can come once our privacy page says that we keep testers’ addresses.'), el('label', {}, 'Email', field), choice, el('div', { class: 'end' }, said(), send, closer('Cancel')))
}

async function testerCard(one) {
  // Whether the link works depends on the version that is on the website.
  if (!board?.at) await look()
  const step = (id, { state, number }) => {
    const store = STORES[id]
    const open = store && el('a', { class: 'link', href: store.at, target: '_blank', rel: 'noopener noreferrer' }, 'Open ' + store.name)
    const done = act({ what: 'testerDone', email: one.email, on: id }, thenTester(one.email))
    // A wrong press would take them off our list while the store still has them.
    const isDone = store && (state === 'leaving' ? button('It’s done', () => asking(el('h2', {}, `Off at ${store.whose}?`), el('p', {}, one.email), el('div', { class: 'end' }, said(), doing('Yes, they’re off', done), closer('Cancel')))) : doing('It’s done', done, 'link'))
    const [note, ...more] = store ? state === 'done' ? ['Added by hand. New versions come by themselves.'] : [state === 'wanted' ? store.add : store.leave, open, isDone]
      : state === 'leaving' ? ['Waits for the signer. It takes them off the website’s list. Then they get no more test versions.']
        : state === 'wanted' ? ['Waits for the signer. It puts them on the website’s list. Then their link is here.']
          : !board?.everybody ? ['We can’t see which version is on the website, so there is no link right now.']
            : board.everybody.build < KNOWS_LINK ? [`Waits for a release. ${board.everybody.name}, the version on the website, doesn’t know the link yet.`]
              : ['Send them their own link. New versions come by themselves.', copying(`https://tiptop.biskremer.com/test#${number}`, 'link')]
    return el('div', { class: 'row todo' }, el('div', {}, el('b', {}, PLATFORMS[id].name), el('small', {}, note)), ...more)
  }
  const on = TESTED.filter(id => one.on[id]), isGoing = isGone(one)
  asking(face(one.email), el('h2', {}, one.email), isGoing && el('p', {}, 'Removed. This is left:'), el('div', { class: 'group' }, ...on.map(id => step(id, one.on[id]))),
    el('div', { class: 'end' }, said(), closer('Close', 'main'), button(isGoing ? 'Add again' : 'Change platforms', () => changeTester(one)),
      !isGoing && button('Remove tester', () => asking(el('h2', {}, `Remove ${one.email}?`), el('p', {}, 'Then they get no more test versions.'), el('div', { class: 'end' }, said(),
        doing('Remove', act({ what: 'setTester', email: one.email, on: [] }, thenTester(one.email))), closer('Cancel'))))))
}
function changeTester(one) {
  const before = TESTED.filter(id => one.on[id] && one.on[id].state !== 'leaving')
  const [choice, on] = tiles(before, () => { save.disabled = !on().length || String(on()) === String(before) })
  const save = doing('Save', () => act({ what: 'setTester', email: one.email, on: on() }, thenTester(one.email))())
  save.disabled = true
  asking(el('h2', {}, 'What do they test?'), el('p', {}, one.email), choice, el('div', { class: 'end' }, said(), save, closer('Cancel')))
}
