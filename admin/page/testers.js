'use strict'
/* The page "Testers". It uses the parts of admin.js, which comes after it. */

const STORES = {
  iphone: { whose: 'Apple', name: 'App Store Connect', at: 'https://appstoreconnect.apple.com/', add: 'Add them to your team there, then to TestFlight.', then: 'Apple sends them an email.' },
  android: { whose: 'Google', name: 'Google Play', at: 'https://play.google.com/console/', add: 'Add the address to the internal test.', then: 'Then send them the link from there.' },
}
const TESTED = ['mac', 'iphone', 'android']
const isGone = one => Object.values(one.on).every(({ state }) => state === 'leaving')

function drawTesters() {
  if (!own) return noAnswer()
  const add = el('button', { type: 'button', class: 'main' }, 'Add tester')
  add.onclick = askTester
  const cell = (one, id) => {
    const { state, number } = one.on[id] || {}, store = STORES[id], has = words => el('span', { class: 'has' }, words)
    const inside = store ? [state === 'done' ? has('Added') : button(`${state === 'wanted' ? 'Add' : 'Remove'} at ${store.whose}`, () => byHand(one, id))]
      : state === 'done' ? [has('Link ready'), copying(linkOf(number), 'link')] : [el('span', {}, !own.isListOnline ? 'Not known right now' : state === 'wanted' ? 'No test versions yet' : 'Not removed yet')]
    return el('td', { class: state ? '' : 'no', 'data-of': id === 'iphone' ? 'iPhone' : PLATFORMS[id].name }, state ? el('div', { class: 'cell' }, ...inside) : el('span', { class: 'soft', role: 'img', 'aria-label': 'Not a tester here' }, '–'))
  }
  const all = own.testers, left = all.reduce((sum, one) => sum + Object.keys(STORES).filter(id => one.on[id] && one.on[id].state !== 'done').length, 0)
  const note = 'They get each new version first.' + (left ? ` ${left === 1 ? 'One thing is' : left + ' things are'} left for you.` : '')
  return [el('div', { class: 'head' }, el('div', {}, el('h1', { tabIndex: -1 }, 'Testers'), el('p', {}, note)), add),
    el('div', { class: 'group' }, all.length ? el('table', { class: 'testers' }, el('thead', {}, el('tr', {}, el('th', {}, all.length === 1 ? '1 person' : all.length + ' people'), ...TESTED.map(id => el('th', { scope: 'col' }, picture(id), PLATFORMS[id].name)))),
      el('tbody', {}, ...all.map(one => {
        const person = el('button', { type: 'button', class: 'who' }, face(one.email), el('span', {}, el('b', {}, one.email), el('small', {}, isGone(one) ? 'Removed, something is left' : 'Since ' + when(one.made))))
        person.onclick = () => testerCard(one)
        return el('tr', {}, el('td', {}, person), ...TESTED.map(id => cell(one, id)))
      }))) : row(el('span', { class: 'soft' }, 'Nobody yet'))),
    el('p', { class: 'soft small under' }, 'Windows has no test version yet. People you added at Apple or Google yourself aren’t shown.')]
}
/** Only whoever has it gets test versions, so it goes to one person. */
const linkOf = number => 'https://tiptop.biskremer.com/test#' + number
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
  asking(el('h2', {}, 'Add a tester'), el('label', {}, 'Email', field), choice, el('div', { class: 'end' }, said(), send, closer('Cancel')))
}

/** What only a person can do at a store, step by step. */
function byHand(one, id) {
  const store = STORES[id], isNew = one.on[id].state === 'wanted'
  const step = (at, words, more) => el('li', {}, el('span', { 'aria-hidden': 'true' }, at), el('div', {}, words), more)
  const big = picture(id)
  big.className = 'big'
  asking(big, el('h2', {}, `${isNew ? 'Add' : 'Remove'} them at ${store.whose}`), el('p', {}, 'We can’t do this for you. ' + (isNew ? store.then : 'Until then they get new versions.')),
    el('ol', { class: 'steps' }, step(1, one.email, copying(one.email, 'link', 'Copy')), step(2, isNew ? store.add : 'Take the address out there.', el('a', { class: 'link', href: store.at, target: '_blank', rel: 'noopener noreferrer', 'aria-label': 'Open ' + store.name }, 'Open'))),
    el('div', { class: 'end' }, said(), doing(isNew ? 'I’ve added them' : 'I’ve removed them', act({ what: 'testerDone', email: one.email, on: id }, done)), closer('Later')))
}
function testerCard(one) {
  const step = (id, { state, number }) => {
    const store = STORES[id]
    if (store) return state === 'done' ? row(PLATFORMS[id].name, `Added at ${store.whose}.`)
      : row(PLATFORMS[id].name, state === 'wanted' ? `Doesn’t have it yet. Add them at ${store.whose}.` : `Still gets new versions. Remove them at ${store.whose}.`, button(state === 'wanted' ? 'Add' : 'Remove', () => byHand(one, id)))
    // The owner's Mac carries the list to our website every five minutes.
    return state === 'done' ? row('Mac', 'Send them their link. We can’t see whether they used it.', copying(linkOf(number), 'link'))
      : row('Mac', !own.isListOnline ? 'Our website doesn’t answer, so we don’t know right now.' : state === 'wanted' ? 'Their link comes in about ten minutes, while your Mac is on.' : 'They’re off in about ten minutes, while your Mac is on. Until then they get test versions.')
  }
  const on = TESTED.filter(id => one.on[id]), isGoing = isGone(one)
  asking(face(one.email), el('h2', {}, one.email), isGoing && el('p', {}, 'Removed. This is left:'), el('div', { class: 'group' }, ...on.map(id => step(id, one.on[id]))),
    el('div', { class: 'end' }, said(), closer('Done', 'main'), button(isGoing ? 'Add again' : 'Change devices', () => changeTester(one)),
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
