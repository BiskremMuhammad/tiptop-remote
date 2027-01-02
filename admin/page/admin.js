'use strict'
const main = document.getElementById('main')
const header = document.getElementById('top')
const card = document.getElementById('card')
const root = document.documentElement
const NAMES = { google: 'Google', apple: 'Apple' }
const HAPPENED = {
  firstSignIn: 'First sign-in', signedIn: 'Signed in', signedOut: 'Signed out', signedOutEverywhere: 'Signed out everywhere', passkeyAdded: 'Passkey added', passkeyRemoved: 'Passkey removed', passkeyRenamed: 'Passkey renamed',
  codeAdded: 'Authenticator added', codeRemoved: 'Authenticator removed', recoveryMade: 'New recovery codes', recoveryUsed: 'Recovery code used', wayAdded: 'Sign-in added', wayRemoved: 'Sign-in removed',
  secondStepForgotten: 'Second step reset', releaseKeyAdded: 'Release passkey added', releaseKeyRemoved: 'Release passkey removed', releaseKeyRenamed: 'Release passkey renamed',
}
const ROLES = { super: 'Super admin', admin: 'Admin', support: 'Support', viewer: 'Viewer' }
const WHY = {
  no: 'That didn’t work.', out: 'You’re signed out. Sign in again.', tooMany: 'Too many tries. Wait a few minutes.', provider: 'Google or Apple can’t be reached. Try again later.',
  last: 'This is the last one, so it stays.', full: 'You have too many passkeys. Remove one first.', passkeyFirst: 'Here you need a passkey.',
  notYours: 'Your role can’t do that.', yourself: 'Another super admin has to do that.', theirPasskeyFirst: 'They need a passkey first.', already: 'They’re in the team already.',
  alreadyTests: 'They’re a tester already.', tooManyTesters: 'There are too many testers.', noPlatform: 'Choose what they test.',
  github: 'GitHub doesn’t answer. Try again in a moment.', another: 'Another version waits now. Look again.', noReleaseKey: 'Releasing is set up on the Mac first.',
  noAddress: 'That isn’t an email address.', noName: 'Type a name.', notHere: 'That isn’t there any more.',
}

// Every text goes in as text, never as HTML.
function el(name, about, ...inside) {
  const one = document.createElement(name)
  for (const [key, value] of Object.entries(about || {})) key === 'class' ? (one.className = value) : key in one ? (one[key] = value) : one.setAttribute(key, value)
  one.append(...inside.filter(part => part != null && part !== false))
  return one
}
/** "today, 15:01", "yesterday, 09:12" or "29 Dec, 18:05". */
function when(time) {
  const [then, now] = [new Date(time), new Date()]
  const days = Math.round((new Date(now).setHours(0, 0, 0, 0) - new Date(then).setHours(0, 0, 0, 0)) / 86400000)
  const day = ['today', 'yesterday'][days] || then.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', ...(then.getFullYear() !== now.getFullYear() && { year: 'numeric' }) })
  return day + ', ' + then.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' })
}
const When = time => when(time).replace(/^[ty]/, letter => letter.toUpperCase())

async function ask(path, body) {
  const answer = await fetch('/api/' + path, body === undefined ? {} : { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) }).catch(() => null)
  const says = await answer?.json().catch(() => ({})) ?? {}
  if (!answer?.ok) throw Object.assign(new Error(says.error), { why: WHY[says.error] || (answer ? 'That didn’t work.' : 'The dashboard can’t be reached.') })
  return says
}

// Passkeys speak in bytes, the server in text.
const bytes = text => Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), sign => sign.charCodeAt(0))
const text = some => btoa(String.fromCharCode(...new Uint8Array(some))).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '')
const ids = some => (some || []).map(one => ({ ...one, id: bytes(one.id) }))

async function usePasskey(question) {
  const wants = question.publicKey
  const made = await navigator.credentials.get({ publicKey: { ...wants, challenge: bytes(wants.challenge), allowCredentials: ids(wants.allowCredentials) } })
  const { authenticatorData, clientDataJSON, signature, userHandle } = made.response
  return { id: made.id, rawId: text(made.rawId), type: made.type,
    response: { authenticatorData: text(authenticatorData), clientDataJSON: text(clientDataJSON), signature: text(signature), userHandle: userHandle && text(userHandle) } }
}
/** Who keeps passkeys, by the number that each one puts into a new one. From the public list at github.com/passkeydeveloper/passkey-authenticator-aaguids. */
const KEEPERS = {
  'fbfc3007-154e-4ecc-8c0b-6e020557d7bd': 'Apple Passwords', 'dd4ec289-e01d-41c9-bb89-70fa845d4bf2': 'Apple Passwords', 'ea9b8d66-4d01-1d21-3ce4-b6b48cb575d4': 'Google Password Manager',
  'adce0002-35bc-c60a-648b-0b25f1f05503': 'Chrome', '771b48fd-d3d4-4f74-9232-fc157ab0507a': 'Edge', 'b5397666-4885-aa6b-cebf-e52262a439a2': 'Chromium',
  '08987058-cadc-4b81-b6e1-30de50dcbe96': 'Windows Hello', '9ddd1817-af5a-4672-a2b9-3e3dd95000a9': 'Windows Hello', '6028b017-b1d4-4c02-b4b3-afcdafc96bb2': 'Windows Hello', 'd3452668-01fd-4c12-926c-83a4204853aa': 'Microsoft Password Manager',
  'd548826e-79b4-db40-a3d8-11116f7e8349': 'Bitwarden', 'bada5566-a7aa-401f-bd96-45619a55120d': '1Password', '50726f74-6f6e-5061-7373-50726f746f6e': 'Proton Pass', '531126d6-e717-415c-9320-3d9aa6981239': 'Dashlane',
  '0ea242b4-43c4-4a1b-8b17-dd6d0b6baec6': 'Keeper', 'b84e4048-15dc-4dd0-8640-f4f60813c8af': 'NordPass', 'b78a0a55-6ef8-d246-a042-ba0f6d55050c': 'LastPass', 'f3809540-7f14-49c1-a8b3-8f813b225541': 'Enpass',
  'fdb141b2-5d84-443e-8a35-4698c205a502': 'KeePassXC', 'eaecdef2-1c31-5634-8639-f1cbd9c00a08': 'KeePassDX', '53414d53-554e-4700-0000-000000000000': 'Samsung Pass',
}
/** The best name that a browser can really know: who keeps it, and the kind of device it was made with. Many say nothing about the keeper, and then it isn't named. */
function bestName(made, agent = navigator.userAgent, touches = navigator.maxTouchPoints) {
  const about = new Uint8Array(made.response.getAuthenticatorData?.() || []).slice(37, 53)
  const keeper = KEEPERS[[...about].map(one => one.toString(16).padStart(2, '0')).join('').replace(/^(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-')]
  // An iPad says that it is a Mac, but no Mac has a touch screen.
  const kind = [[/iPhone/, 'iPhone'], [/iPad/, 'iPad'], [/Android/, 'Android'], [/Mac OS X/, touches > 1 ? 'iPad' : 'Mac'], [/Windows/, 'Windows PC'], [/Linux/, 'Linux']].find(([part]) => part.test(agent))?.[1]
  // Made with something else than this device: then the browser doesn't say with what.
  const own = made.authenticatorAttachment !== 'cross-platform' && kind
  const other = (made.response.getTransports?.() || []).includes('usb') ? 'Security key' : 'Another device'
  return [keeper, own || (made.authenticatorAttachment === 'cross-platform' ? !keeper && other : '')].filter(Boolean).join(', ') || 'Passkey'
}
/** $to: where the server takes it. One for releasing is never one for signing in. */
async function makePasskey(question, to = 'passkey') {
  const wants = question.publicKey
  const made = await navigator.credentials.create({ publicKey: { ...wants, challenge: bytes(wants.challenge), user: { ...wants.user, id: bytes(wants.user.id) }, excludeCredentials: ids(wants.excludeCredentials) } })
  const { attestationObject, clientDataJSON } = made.response
  const taken = (who?.passkeys || []).map(one => one.name), best = bestName(made)
  let name = best
  for (let count = 2; taken.includes(name); count++) name = `${best} ${count}`
  const saved = await ask(to, { name, passkey: { id: made.id, rawId: text(made.rawId), type: made.type, response: { attestationObject: text(attestationObject), clientDataJSON: text(clientDataJSON) } } })
  return { ...saved, id: made.id }
}

let wrong = { '?no': 'That sign-in can’t open this page.', '?later': WHY.provider, '?busy': WHY.tooMany }[location.search] || ''
if (location.search) history.replaceState(null, '', '/' + location.hash)

/* ---------- Small parts ---------- */

function drawing(size, path, kind) {
  const [all, line] = ['svg', 'path'].map(name => document.createElementNS('http://www.w3.org/2000/svg', name))
  all.setAttribute('viewBox', `0 0 ${size} ${size}`)
  all.setAttribute('aria-hidden', 'true')
  all.setAttribute('class', kind)
  line.setAttribute('d', path)
  all.append(line)
  return all
}
const ICONS = { chev: 'M7 4l5 5-5 5', arrow: 'M3 9h12M10 4l5 5-5 5', check: 'M3.5 9.5l3.5 3.5 7.5-8', none: 'M6 9h6', menu: 'M3 6h12M3 12h12', out: 'M6 12l6.5-6.5M7 5h6v6' }
const icon = (name, more = '') => drawing(18, ICONS[name], 'i ' + more)
const finger = () => drawing(24, 'M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21.02c.12-.6.43-2.3.5-3.02M2 12a10 10 0 0 1 18-6M2 16h.01M21.8 16c.2-2 .131-5.354 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2', 'finger')
// The real sizes, so that nothing jumps while a picture comes.
const SIZES = { mac: [563, 436], iphone: [417, 510], android: [237, 496], windows: [560, 456], website: [387, 300], server: [614, 284], signer: [418, 184] }
function device(name, height) {
  const [width, high] = SIZES[name]
  const all = el('span', { class: 'dev' }, el('img', { width, height: high, src: `/img/${name}.webp`, alt: '' }))
  all.style.height = height + 'px'
  all.style.width = Math.round(height * width / high) + 'px'
  return all
}
/** Both are there, and only the one for this look is shown and fetched. */
const logo = (name, [width, height], kind = '') => ['light', 'dark'].map(theme => el('img', { loading: 'lazy', width, height, class: `${kind} on-${theme}`, src: `/img/${name}-${theme}.webp`, alt: '' }))
const dot = (words, kind = '') => el('span', { class: 'dot ' + kind }, words)
const row = (words, note, end, start) => el('div', { class: 'row' }, start, el('div', {}, el('b', {}, words), note && el('small', {}, note)), end)
const go = (to, words, note) => el('a', { class: 'row', href: '#/' + to }, el('div', {}, el('b', {}, words), note && el('small', {}, note)), icon('chev', 'chev'))
const part = (name, more, ...rows) => el('section', {}, el('div', { class: 'label' }, el('h2', {}, name), more), el('div', { class: 'group' }, ...rows))

function button(words, work, kind = 'link') {
  const one = el('button', { type: 'button', class: kind }, words)
  one.onclick = () => run(work, one)
  return one
}
/** A round way in: only its sign, and its name for a screen reader and as a tip. While it waits, a ring turns in it and the others can't be pressed. */
function circle(name, sign, work, kind) {
  const one = el('button', { type: 'button', class: kind, title: name, 'aria-label': name }, sign)
  one.onclick = () => {
    for (const other of one.parentNode.children) other.disabled = true
    one.classList.add('busy')
    one.setAttribute('aria-busy', 'true')
    one.replaceChildren(el('i', { class: 'spin', 'aria-hidden': 'true' }))
    main.querySelector('.said').replaceChildren()
    // Nothing is given back here: it ends with another page, or the door is drawn again.
    run(work)
  }
  return one
}
const withPasskey = () => circle('Use a passkey', drawing(24, 'M9.4 2.7a4.3 4.3 0 1 1 0 8.6 4.3 4.3 0 0 1 0-8.6zM9.4 13c-4.3 0-7.4 2.5-7.4 6v.9c0 .6.5 1.1 1.1 1.1h11.1v-3.5a5.6 5.6 0 0 1-1.6-3.9c0-.1 0-.2.01-.3A11 11 0 0 0 9.4 13zM18.3 9.6a3.9 3.9 0 0 0-1.5 7.5v4.5l1.5 1.5 2.4-2.4-1.4-1.4 1.4-1.4-1-1a3.9 3.9 0 0 0-1.4-7.3zm0 2.1a1.15 1.15 0 1 1 0 2.3 1.15 1.15 0 0 1 0-2.3z', 'sign'),
  async () => { await ask('signin', await usePasskey(await ask('signin/ask', {}))); await show() }, 'own')
// Google and Apple have rules for these buttons: their own mark, only their colours, and the same size for both.
const through = provider => circle('Continue with ' + NAMES[provider], el('img', { src: { google: '/google.png', apple: '/apple.svg' }[provider], width: 24, height: 24, alt: '' }), () => leave(provider), provider)
const reason = error => error.why || (error.name === 'NotAllowedError' ? 'The passkey wasn’t used. Try again.' : error.name === 'InvalidStateError' ? 'This device already has a passkey for this page.' : 'That didn’t work.')
async function run(work, one) {
  if (one) one.disabled = true
  wrong = ''
  try {
    await work()
    if (one) one.disabled = false
  } catch (error) {
    wrong = reason(error)
    await show()
  }
}
const said = () => el('p', { class: 'said', role: 'alert' }, wrong)

/* ---------- Before somebody is in, and between ---------- */

function door(title, note, ...parts) {
  shown = null
  header.hidden = true
  closeCard()
  const isFirst = title.includes('Tiptop')
  main.className = isFirst ? 'door first' : 'door'
  main.replaceChildren(...(isFirst ? logo('logo', [760, 665], 'logo') : [finger()]), el('h1', { tabIndex: -1 }, title), ...(note ? [el('p', { class: 'note' }, note)] : []),
    ...parts.filter(one => one?.matches?.('.codes')), el('div', { class: 'in' }, ...parts.filter(one => one && !one.matches('.codes')), said()))
  document.title = isFirst ? title : title + ', Tiptop'
  if (!wrong) main.querySelector('h1').focus()
}
function typed(words, name, work, more) {
  const field = el('input', { class: 'field', autocomplete: 'one-time-code', autocapitalize: 'characters', spellcheck: false, required: true, ...more })
  const form = el('form', {}, el('label', {}, words, field), el('button', { type: 'submit', class: 'main' }, name))
  form.onsubmit = event => { event.preventDefault(); run(() => work(field.value), form.lastChild) }
  return form
}
const codeField = work => typed('Code from your authenticator app', 'Continue', work, { inputMode: 'numeric' })

/** What stands in the link from an invitation. The part after # never leaves the browser by itself, so it is in nobody's log. */
const invitation = () => /^#\/join\/([\w-]{43})$/.exec(location.hash)?.[1]
async function leave(provider) {
  location.href = (await ask('start', { provider, invitation: invitation() })).to
}

/** $then: after a lost passkey it goes on where that one can be removed. */
function recovery(codes, then = '') {
  wrong = ''
  door('Keep these codes safe', 'If you lose your passkeys, each of these helps once. You see them only now.',
    el('div', { class: 'codes', translate: false }, ...codes.map(code => el('code', {}, code))), button('I kept them', () => { if (then) history.replaceState(null, '', then); return show() }, 'main'))
}
function authenticator(made) {
  door('Your authenticator app', 'Scan this, or type the key. Then type the code that the app shows.',
    el('img', { class: 'key', src: 'data:image/png;base64,' + made.picture, alt: 'The key as a picture' }), el('code', {}, made.secret),
    codeField(async code => { const done = await ask('code', { code }); done.recovery ? recovery(done.recovery) : await show() }))
}

function half(me) {
  const stop = button('Not now', async () => { await ask('out', {}); await show() })
  if (me.mustSetUp) {
    return door('One more step', 'Make a passkey. From then on a fingerprint or a look is enough.' + (me.passkey ? ' After that you can remove the one you lost.' : ''),
      me.passkeys.length > 0 && part('The ones you have', null, ...me.passkeys.map(name => row(name))),
      button('Make a passkey', async () => recovery((await makePasskey(await ask('setup', { what: 'addPasskey' }))).recovery, me.passkey && '/#/you'), 'main'),
      me.role !== 'super' && !me.passkey && button('Use an authenticator app', async () => authenticator(await ask('setup', { what: 'addCode' }))), stop)
  }
  door('Second step', '', me.passkey && button('Use your passkey', async () => { await ask('second', { passkey: await usePasskey(await ask('second/ask', {})) }); await show() }, 'main'),
    me.code && codeField(async code => { await ask('second', { code }); await show() }),
    me.recovery && el('details', {}, el('summary', {}, 'I’ve lost it'), typed('One of your recovery codes', 'Continue', async code => { await ask('second', { recovery: code }); await show() })), stop)
}

/** Does something that needs a fresh proof, and gives $done what comes back. */
function act(what, done) {
  return async () => {
    const question = await ask('ask', what)
    const go = async proof => done(await ask('do', { do: what, proof }))
    if (!question.code) return go({ passkey: await usePasskey(question) })
    door('Is it you?', '', codeField(code => go({ code })), button('Not now', show))
  }
}

/* ---------- What the pages say ---------- */

const PLATFORMS = {
  mac: { name: 'Mac', height: 176, updates: 'Each Mac updates by itself.' },
  iphone: { name: 'iPhone and iPad', height: 206, store: 'Apple', testers: 'TestFlight' },
  android: { name: 'Android', height: 200, store: 'Google', testers: 'Google’s internal test' },
  windows: { name: 'Windows', height: 184, updates: 'Each PC updates by itself.' },
}
const IDS = Object.keys(PLATFORMS)
/** A second version of the same day is "1.26.1231 (2)" in the text and "1.26.1231" everywhere else. */
const plain = name => name.split(' ')[0]

/** "Build 1756, today", or without the day when nobody says it. */
function built({ build, made }) {
  const time = Date.parse(made)
  return `Build ${build}` + (time ? ', ' + when(time).split(',')[0].replace(/ \d{4}$/, '') : '')
}
/** What is new in exactly that version. A list names two versions of one day alike, and then only the newest one is certain. */
function notes(name, isNewest) {
  const all = board.new.filter(one => plain(one.version) === name)
  return isNewest || all.length === 1 ? all[0] : undefined
}
/** What we know of one platform. Only what somebody told us: what nobody told us says so. */
function known(id) {
  const { new: news, testers, stores } = board, everybody = releases.mac?.everybody || board.everybody
  const newest = news[0]?.version
  if (id === 'mac') {
    // The list for testers stays behind when everybody has something newer, and then they take that.
    const has = testers && everybody ? (testers.build > everybody.build ? testers : everybody) : testers || everybody
    // The name alone doesn't tell two versions of one day apart. The build that went to the stores does.
    const sent = [stores?.iphone, stores?.android].find(one => one?.version === newest)
    const isNewest = one => Boolean(newest && one && one.name === plain(newest) && (sent ? one.build >= sent.build : newest === one.name))
    return { testers: has?.name, build: has?.build, testersNote: has ? built(has) : 'No answer', all: everybody?.name, allNote: everybody ? built(everybody) : 'No answer',
      hasNewest: isNewest(has), isOut: isNewest(everybody), news: notes(has?.name, isNewest(has)) }
  }
  if (id === 'windows') {
    // There may be no version yet, for nobody. That is known only when the server could look.
    const { state, version, wasOut, everybody: out } = releases.windows || {}
    return { testers: version?.name, testersNone: 'None yet', testersNote: version ? built(version) : 'No test version for Windows', all: out?.name, allNone: ['off', 'unknown', undefined].includes(state) ? undefined : wasOut ? 'None' : 'None yet', allNote: out ? built(out) : '', news: notes(version?.name) }
  }
  const one = stores?.[id]
  return { testers: one && plain(one.version), testersNone: stores ? 'Not known here yet' : 'No answer', testersNote: one ? `${PLATFORMS[id].testers}, build ${one.build}` : stores ? 'None of the last releases went there' : '',
    allNote: `Only ${PLATFORMS[id].store} can say`, hasNewest: Boolean(newest && one?.version === newest), news: news.find(each => each.version === one?.version) }
}

const isSilent = () => !board.new.length && !board.everybody && !board.testers && !board.stores
const signerIs = ({ signer } = board) => !signer ? 'unknown' : signer.stopped ? 'stopped' : Date.now() - Date.parse(signer.time) < 26 * 3600 * 1000 ? 'awake' : 'silent'

/** The runs of one change together. The newest of each kind comes first and is the one that counts. */
function changes() {
  const all = new Map()
  for (const run of board.runs) {
    const key = [run.kind === 'Release', run.merged, run.title].join()
    if (!all.has(key)) all.set(key, [])
    if (!all.get(key).some(other => other.kind === run.kind)) all.get(key).push(run)
  }
  return [...all.values()]
}
const KINDS = { CI: 'Mac, iPhone, Android or server', Windows: 'Windows' }
const list = names => names.join(', ').replace(/, ([^,]*)$/, ' and $1')
/** How a change is doing, and the run that decides it. */
function result(runs) {
  // GitHub calls a release failed when one of several tries was. What counts is what went out.
  const shipped = runs[0].kind === 'Release' && runs[0].status === 'completed' && board.stores?.runs.find(one => one.id === runs[0].id)
  if (shipped) return [!shipped.missing.length ? dot('Passed') : dot(shipped.missing.includes('Mac') ? 'Nothing went out' : list(shipped.missing) + ' didn’t go out', 'bad'), runs[0]]
  const failed = runs.find(run => ['failure', 'timed_out', 'startup_failure'].includes(run.result))
  if (failed) return [dot(KINDS[failed.kind] ? KINDS[failed.kind] + ' failed' : 'Failed', 'bad'), failed]
  const goesOn = runs.find(run => run.status !== 'completed')
  if (goesOn) return [dot(goesOn.status === 'in_progress' ? 'Running' : 'Waiting for a machine', 'away'), goesOn]
  const stopped = runs.find(run => run.result === 'cancelled')
  if (stopped) return [dot('Stopped', 'away'), stopped]
  return [runs.some(run => run.result === 'success') ? dot('Passed') : dot('Not needed', 'away'), runs[0]]
}

/* ---------- Pages ---------- */

/** The middle of Releases: the devices, and which version is where. */
function stage(at, now, choose) {
  const side = (name, version, none, note, kind = '') => el('div', { class: kind }, el('h3', {}, name), el('strong', { class: !version ? 'none' : kind && 'soft' }, version || none), el('small', {}, note))
  // The devices are for the pointer only: the keyboard and a screen reader have the row above.
  return [el('div', { class: 'stage', 'aria-hidden': true }, ...IDS.map((one, i) => {
    const each = el('button', { type: 'button', tabIndex: -1 }, device(one, Math.round(PLATFORMS[one].height * 1.24)))
    each.dataset.at = (i - at + 4) % 4
    each.onclick = () => choose(one)
    return each
  })), el('div', { class: 'versus num' + (now.crosses === 'held' ? ' held' : '') }, side('Testers', now.testers, now.testersNone || 'No answer', now.testersNote), icon('arrow'),
    side('Everybody', now.all, now.allNone || (IDS[at] === 'mac' ? 'No answer' : 'Not known here yet'), now.allNote, now.crosses === 'arrives' ? 'arrives' : ''))]
}

const PAGES = { home: 'Home', releases: 'Releases', testers: 'Testers', insights: 'Insights', team: 'Team', server: 'Server', you: 'Your sign-in' }
/** The pages with data of their own, which the server gives at /api/<name>, and who sees them. It asks once, when the page comes up. */
const DATA = { testers: ['super', 'admin'], team: ['super'] }
const maySee = name => !DATA[name] || DATA[name].includes(who?.role)
const hero = (title, note, ...more) => el('section', { class: 'hero' }, el('h1', { tabIndex: -1 }, title), el('p', {}, note), ...more)

const noAnswer = () => [el('div', { class: 'middle' }, hero('No answer', silence, button('Try again', show, 'main')))]

const DRAW = {
  testers: () => drawTesters(),
  home(me) {
    const [silent, newest] = [isSilent(), board.new[0] && plain(board.new[0].version)]
    const now = Object.fromEntries(IDS.map(id => [id, known(id)]))
    const some = IDS.filter(id => now[id].hasNewest)
    const isShipping = board.runs.some(run => run.kind === 'Release' && run.merged && run.status !== 'completed')
    const [title, note] = silent ? ['Can’t see the versions', 'No answer. We try again every five minutes.'] : !newest ? ['Can’t see the newest version', 'No answer. We try again every five minutes.']
      : some.length ? [newest + ' is with testers', now.mac.isOut ? 'Everybody has it on the Mac.' : 'Try it on your devices first.']
        : [newest + ' isn’t with testers yet', isShipping ? 'It’s on its way.' : 'See below what waits.']
    const says = (version, none) => el('dd', { class: version ? '' : 'soft' }, version || (none || 'No answer').replace(' here yet', ''))
    const devices = IDS.map(id => el('a', { href: '#/releases/' + id }, el('span', { class: 'place' }, device(id, PLATFORMS[id].height)), el('b', {}, PLATFORMS[id].name),
      el('dl', { class: 'num' }, el('dt', {}, 'Testers'), says(now[id].testers, now[id].testersNone), el('dt', {}, 'Everybody'), says(now[id].all, id === 'mac' ? '' : 'Not known'))))
    const signer = signerIs()
    const names = { mac: 'Mac', iphone: 'iPhone, iPad', android: 'Android' }
    const needs = !newest ? [] : ['mac', 'iphone', 'android'].filter(id => (id === 'mac' ? board.testers && board.everybody : board.stores) && !now[id].hasNewest).map(id =>
      go('releases/' + id, `${PLATFORMS[id].name} testers don’t have ${newest}`, id !== 'mac' ? (isShipping ? 'It’s on its way' : 'It wasn’t sent') : { stopped: 'The signer has stopped', awake: 'It waits for the signer', silent: 'No sign of life from the signer', unknown: 'We can’t see the signer right now' }[signer]))
    if (newest && some.length && !now.mac.isOut) needs.unshift(go('releases/' + some[0], `Try ${newest} on your devices`, list(some.flatMap(id => names[id].split(', ')))))
    if (signer === 'silent' || signer === 'stopped' && now.mac.hasNewest) needs.push(go('server', signer === 'silent' ? 'No sign of life from the signer' : 'The signer has stopped', 'New Mac versions wait'))
    if (me.testersToDo?.people) needs.push(go('testers', (me.testersToDo.people === 1 ? '1 tester' : me.testersToDo.people + ' testers') + ' to add or remove', 'At ' + list(me.testersToDo.at.map(id => STORES[id].whose))))
    const tests = changes()[0]
    const running = [['server', board.server?.works], ['website', board.website]].filter(([, works]) => !works).map(([name]) => name)
    return [hero(title, note), el('nav', { class: 'line', 'aria-label': 'Versions' }, ...devices), el('div', { class: 'two' },
      part('Needs you', null, ...(needs.length ? needs : [row(el('span', { class: 'soft' }, board.missing.length ? 'We can’t tell everything right now' : 'Nothing right now'))])),
      part('Running', el('a', { class: 'link', href: '#/server' }, 'Show all'), row('Server and website', running.length === 1 ? `The ${running[0]} doesn’t answer` : '', running.length ? dot('No answer', 'bad') : dot('Working')),
        row('Tests of the newest change', '', tests ? result(tests)[0] : dot('No answer', 'bad'))))]
  },
  releases(me, id) {
    const at = Math.max(0, IDS.indexOf(id)), now = known(IDS[at]), { news } = now
    const choose = one => { history.replaceState(null, '', '#/releases/' + one); draw() }
    const choice = el('div', { class: 'choice', role: 'group', 'aria-label': 'Platform' }, ...IDS.map(one => {
      const each = el('button', { type: 'button', 'aria-pressed': one === IDS[at] }, PLATFORMS[one].name)
      each.onclick = () => choose(one)
      return each
    }))
    return [el('div', { class: 'hero' }, el('h1', { tabIndex: -1, class: 'mid' }, 'Releases'), choice, ...stage(at, crossing(now, IDS[at]), choose),
      el('div', { class: 'act' }, ...release(me, IDS[at], now))),
    news && el('section', { class: 'group news' }, el('h2', {}, 'What’s new in ' + plain(news.version)),
      el('div', { class: 'cols' }, ...news.groups.map(group => el('div', {}, el('h3', {}, group.name), el('ul', {}, ...group.points.map(point => el('li', {}, point))))))) ]
  },
  insights: () => drawInsights(),
  team() {
    if (!own) return noAnswer()
    const invite = el('button', { type: 'button', class: 'main' }, 'Invite')
    invite.onclick = askInvite
    const member = (one, note, card) => {
      const all = el('button', { type: 'button', class: 'row person' }, face(one.email), el('div', {}, el('b', {}, one.email, one.isYou && el('span', { class: 'soft wide' }, ' You')), el('small', {}, ...note)), el('span', { class: 'role' }, ROLES[one.role]), icon('chev', 'chev'))
      all.onclick = () => card(one)
      return all
    }
    const last = one => one.isYou ? 'Here now' : one.last ? 'Last here ' + when(one.last) : 'Not here for 90 days'
    const cell = is => el('td', {}, el('span', { role: 'img', 'aria-label': is ? 'Yes' : 'No' }, icon(is ? 'check' : 'none', is ? '' : 'soft')))
    return [el('div', { class: 'head' }, el('div', {}, el('h1', { tabIndex: -1 }, 'Team'), el('p', {}, 'Who can use this dashboard.')), invite), el('div', { class: 'stack' },
      el('div', { class: 'group' }, ...own.people.map(one => member(one, one.passkey || one.code ? [one.isYou && el('span', { class: 'narrow' }, 'You. '), el('span', { class: 'wide' }, one.passkey ? 'Passkey. ' : 'Authenticator app. '), last(one)] : [one.ends ? 'Not set up yet, ends ' + day(one.ends) : 'Not set up yet'], memberCard)),
        ...own.invitations.map(one => member(one, ['Invited, ends ' + day(one.ends)], invitationCard))),
      part('Who sees what', null, el('table', {}, el('thead', {}, el('tr', {}, el('td', {}), ...OFFERED.map(role => el('th', { scope: 'col' }, ROLES[role])))),
        el('tbody', {}, ...RIGHTS.map(([words, roles]) => el('tr', {}, el('th', { scope: 'row' }, words), ...OFFERED.map(role => cell(roles.includes(role)))))))),
      part('What happened', null, ...own.log.map(one => row(happened(one, one.email), When(one.at)))))]
  },
  server() {
    const { server, website, signer } = board, is = signerIs()
    const [title, note] = !server?.works ? ['The server doesn’t answer', website ? 'The website does.' : 'The website doesn’t either.'] : !website ? ['The website doesn’t answer', 'The server does.']
      : { stopped: ['The signer has stopped', 'New Mac versions wait. The server and the website work.'], silent: ['No sign of life from the signer', 'New Mac versions wait. The server and the website work.'],
          unknown: ['The server works', 'We can’t see the signer right now.'], awake: ['Everything works', 'Server, website and signer.'] }[is]
    const machine = (picture, height, name, state, soft) => el('div', {}, el('span', { class: 'place' }, device(picture, height)), el('b', {}, name), state, el('small', {}, soft))
    const works = good => good ? dot('Working') : dot('No answer', 'bad')
    return [hero(title, note), el('div', { class: 'shelf' }, machine('website', 150, 'Website', works(website), 'tiptop.biskremer.com'),
      machine('server', 142, 'Server', works(server?.works), server?.works ? `Answers in ${(server.ms / 1000).toFixed(1)} seconds, build ${server.build.slice(0, 7)}` : ''),
      machine('signer', 92, 'Signer', { stopped: dot('Stopped', 'bad'), awake: dot('Awake'), silent: dot('No sign of life', 'bad'), unknown: dot('No answer', 'bad') }[is], signer ? 'Last heard ' + when(signer.time) : 'On your Mac')),
    numbers && el('div', { class: 'since' }, reach(numbers.server), quick(numbers.server)),
    el('div', { class: 'stack' }, part('Tests', el('span', { class: 'soft small' }, 'Each line is one change'), ...(board.runs.length ? changes().slice(0, 10).map(runs => {
      const [state, run] = result(runs)
      const isShip = run.kind === 'Release'
      const one = row(isShip ? 'Shipping: all apps' : run.title, When(runs[0].start) + (isShip ? '' : run.merged ? ', after the merge' : ', before the merge'), el('div', { class: 'runs' }, state,
        el('a', { class: 'soft', href: 'https://github.com/BiskremMuhammad/tiptop-remote/actions/runs/' + Number(run.id), target: '_blank', rel: 'noopener noreferrer', 'aria-label': 'Open at GitHub' }, icon('out'))))
      one.classList.add('test')
      return one
    }) : [row(el('span', { class: 'soft' }, 'No answer'))])))]
  },
  you(me) {
    const again = async () => { await show() }
    const theme = root.dataset.theme
    const looks = el('div', { class: 'choice', role: 'group', 'aria-label': 'Appearance' }, ...[['auto', 'Auto'], ['light', 'Light'], ['dark', 'Dark']].map(([name, words]) => {
      const one = el('button', { type: 'button', 'aria-pressed': theme === name }, words)
      one.onclick = () => {
        root.dataset.theme = name
        try { localStorage.setItem('look', name) } catch { /* Then it lasts until the page is closed. */ }
        looks.querySelectorAll('button').forEach(other => other.setAttribute('aria-pressed', other === one))
      }
      return one
    }))
    return [el('div', { class: 'head' }, el('div', {}, el('h1', { tabIndex: -1 }, 'Your sign-in'), el('p', {}, `${ROLES[me.role] || me.role}, ${me.email}`)), button('Sign out', async () => { await ask('out', {}); await again() })),
      el('div', { class: 'two' }, el('div', { class: 'stack' },
        part('Passkeys', button('Add', act({ what: 'addPasskey' }, async question => { const { id } = await makePasskey(question); await again(); nameCard(id) })),
          ...me.passkeys.map(one => keyRow(one, () => sure(`Remove “${one.name}”?`, [['You can’t sign in with it any more', 'Everywhere else you’re signed out']], 'Remove', { what: 'removePasskey', id: one.id })))),
        releaseKeys(me),
        part('If you lose them', null, row('Recovery codes', me.recoveryLeft + ' left', button('Make new ones', act({ what: 'newRecovery' }, made => recovery(made.recovery)))),
          // It doesn't sign a super admin in, so there is none to set up.
          me.code ? row('Authenticator app', 'Set up', button('Remove', act({ what: 'removeCode' }, again))) : me.role !== 'super' && row('Authenticator app', 'Not set up', button('Set up', act({ what: 'addCode' }, authenticator)))),
        part('Sign in with', null, ...Object.keys(NAMES).map(provider => me.ways.includes(provider) ? row(NAMES[provider], 'Added', button('Remove', act({ what: 'removeWay', provider }, again)))
          : row(NAMES[provider], 'Not added', button('Add', act({ what: 'addWay', provider }, made => { location.href = made.to })))))),
      el('div', { class: 'stack' }, part('Look', null, row('Appearance', 'Only in this browser', looks)),
        part('Signed in', button('Sign out everywhere', async () => { await ask('out/everywhere', {}); await again() }), ...me.sessions.map(one => row(one.browser, (one.isThis ? 'This one' : 'Last used ' + when(one.used)) + (one.passkey ? `. With “${one.passkey}”` : '')))),
        part('What happened', null, ...me.log.map(logRow))))]
  },
}

/* ---------- Passkeys ---------- */

/** Which one has its name open right now: its id. */
let naming = null
const nameField = value => el('input', { class: 'field', value, maxLength: 40, autocomplete: 'off', 'aria-label': 'Name' })
const rename = (id, name) => ask('passkey/name', { id, name })
/** A passkey with its name. $first: what there is to do with it before the two that each one has. $more: what else there is to say about it. */
function keyRow({ id, name, made }, remove, { first, more } = {}) {
  const toRow = () => main.querySelector(`[data-key="${id}"] .link`)?.focus()
  const back = () => { naming = null; drawn = ''; draw(); toRow() }
  if (naming !== id) {
    const one = row(name, 'Added ' + when(made), el('div', { class: 'links' }, first, button('Rename', () => {
      naming = id
      drawn = ''
      draw()
      main.querySelector('.rename .field').select()
    }), remove && button('Remove', remove)))
    if (more) one.firstChild.append(...more.filter(Boolean))
    one.classList.add('named')
    one.dataset.key = id
    one.querySelectorAll('.link').forEach(link => link.setAttribute('aria-label', `${link.textContent} ${name}`))
    return one
  }
  const field = nameField(name), line = el('p', { class: 'said', role: 'alert' })
  const save = el('button', { type: 'submit', class: 'link' }, 'Save'), all = el('form', { class: 'rename' }, field, save, button('Cancel', back), line)
  field.oninput = () => { save.disabled = !field.value.trim() }
  field.onkeydown = event => { if (event.key === 'Escape') back() }
  all.onsubmit = async event => {
    event.preventDefault()
    save.disabled = true
    try {
      await rename(id, field.value)
      naming = null
      await show()
      toRow()
    } catch (error) {
      if (error.message === 'out') return show()
      line.textContent = reason(error)
      save.disabled = false
    }
  }
  return el('div', { class: 'row' }, all)
}
/** After the device's own sheet. The passkey is saved by then, so closing this loses nothing. */
function nameCard(id, then) {
  const one = [...who?.passkeys || [], ...who?.releaseKeys || []].find(other => other.id === id)
  if (!one) return
  const field = nameField(one.name), save = doing('Done', async () => { await rename(id, field.value); await done(); then?.() })
  field.oninput = () => { save.disabled = !field.value.trim() }
  field.onkeydown = event => { if (event.key === 'Enter' && !save.disabled) save.click() }
  asking(el('h2', {}, 'Your passkey is saved'), el('p', {}, 'Give it a name you’ll know later.'), el('label', {}, 'Name', field), el('div', { class: 'end' }, said(), save))
  field.select()
}
/** What stands first when the line is about a passkey. The log keeps the name from that time. */
const ABOUT_KEY = { passkeyAdded: name => `Passkey “${name}” added`, passkeyRemoved: name => `Passkey “${name}” removed`, passkeyRenamed: name => name,
  releaseKeyAdded: name => `Release passkey “${name}” added`, releaseKeyRemoved: name => `Release passkey “${name}” removed`, releaseKeyRenamed: name => name }
function logRow(one) {
  const at = When(one.at)
  if (ABOUT_KEY[one.what] && one.about) return row(ABOUT_KEY[one.what](one.about), at)
  if (HAPPENED[one.what]) return row(HAPPENED[one.what], [at, NAMES[one.about] || one.about.replace(/^(code|passkey), /, (_, how) => ({ code: 'Authenticator app, ', passkey: 'Passkey, ' })[how])].filter(Boolean).join('. '))
  const [about, key] = one.what === 'released' ? one.about.split(', with ') : [one.about]
  return row(happened({ ...one, about }, 'You'), at + (key ? `. With ${key}` : ''))
}

/* ---------- The team ---------- */

// "Support" can do nothing yet that a viewer can't. It is offered once there is a page for it.
const OFFERED = ['super', 'admin', 'viewer']
const NOTES = { super: 'Everything. Releases and gives roles', admin: 'Adds and removes testers', viewer: 'Sees versions, server and tests' }
const RIGHTS = [['See versions, server and tests', ['super', 'admin', 'viewer']], ['Add and remove testers', ['super', 'admin']], ['Release for the Mac', ['super']], ['Invite and give roles', ['super']]]
const face = email => el('span', { class: 'face', 'aria-hidden': true }, email[0].toUpperCase())
const day = time => new Date(time).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' })
/** What $who did, as a sentence. */
function happened({ what, about }, who) {
  const [role, email] = [ROLES[about.split(' ')[0]], about.split(' ')[1]]
  return who + ' ' + ({ invited: `invited ${email} as ${role}`, invitationTakenBack: `took back the invitation for ${email}`, joined: 'joined', roleGiven: `made ${email} ${role === 'Admin' ? 'an' : 'a'} ${role}`,
    memberRemoved: `removed ${email}`, released: `pressed “Release” for ${about}`, releaseHeld: `held ${about} back`, releaseKeyAdded: 'made a release passkey', releaseKeyRemoved: 'removed a release passkey', firstSignIn: 'signed in for the first time', testerAdded: 'added a tester', testerChanged: 'changed what a tester tests', testerRemoved: 'removed a tester', testerAtStore: `noted a tester as done at ${{ iphone: 'Apple', android: 'Google' }[about]}`, secondStepForgotten: 'got a new start with the second step' }[what] || what)
}

/** A button in a card. What goes wrong stands there too, so nothing that was typed is lost. */
function doing(words, work, kind = 'main') {
  const one = el('button', { type: 'button', class: kind }, words)
  one.onclick = async () => {
    // In a table there is no such line.
    const line = one.closest('dialog')?.querySelector('.said') || {}
    one.disabled = true
    line.textContent = ''
    try {
      await work(one)
    } catch (error) {
      if (error.message === 'out') return show()
      line.textContent = reason(error)
    }
    one.disabled = false
  }
  return one
}
function copying(link, kind, words = 'Copy link') {
  const copy = doing(words, async () => {
    try {
      await navigator.clipboard.writeText(link)
      copy.textContent = 'Copied'
    } catch { copy.replaceWith(el('code', {}, link)) }
  }, kind)
  return copy
}
const asking = (...parts) => openCard(el('div', { class: 'ask' }, ...parts))
/** Gives back the choice, and a way to ask which one is pressed. */
function pick(chosen, changed = () => {}) {
  const all = el('div', { class: 'pick', role: 'group', 'aria-label': 'Role' }, ...[...new Set([...OFFERED, chosen])].filter(Boolean).map(role => {
    const one = el('button', { type: 'button', 'aria-pressed': role === chosen }, el('b', {}, ROLES[role]), el('small', {}, NOTES[role] || NOTES.viewer), icon('check'))
    one.onclick = () => {
      all.querySelectorAll('button').forEach(other => other.setAttribute('aria-pressed', other === one))
      chosen = role
      changed()
    }
    return one
  }))
  return [all, () => chosen]
}
const done = async () => { closeCard(); await show() }

function askInvite() {
  const field = el('input', { class: 'field', type: 'email', autocomplete: 'off', placeholder: 'name@example.com' })
  const check = () => { send.disabled = !(field.value.trim() && field.checkValidity() && role()) }
  const [roles, role] = pick('', check)
  const send = doing('Invite', () => sendInvitation(field.value, role()))
  field.oninput = check
  field.onkeydown = event => { if (event.key === 'Enter' && !send.disabled) send.click() }
  send.disabled = true
  asking(el('h2', {}, 'Invite to the team'), el('label', {}, 'Email they use with Google or Apple', field), roles, el('div', { class: 'end' }, said(), send, closer('Cancel')))
}
const sendInvitation = (email, role) => act({ what: 'invite', email, role }, async made => {
  await show()
  const link = `${location.origin}/#/join/${made.invitation}`
  asking(el('h2', {}, 'Send them the link'), el('p', {}, `It works once, for 7 days, only for ${made.email}. You see it only now.`), !made.email.endsWith('@gmail.com') && el('p', { class: 'small' }, own?.hasApple ? 'Google works only if it’s a company account. Otherwise they use Apple.' : 'It has to be a company’s Google account.'),
    el('div', { class: 'end' }, said(), copying(link), closer('Done')))
})()

function memberCard(one) {
  const title = [face(one.email), el('h2', {}, one.email)]
  if (one.isYou) return asking(...title, el('p', {}, own.people.some(other => !other.isYou && other.role === 'super' && other.passkey) ? ROLES[one.role] + '. Another super admin can change your role.' : 'You’re the only super admin.'), el('div', { class: 'end' }, closer('Done', 'main')))
  const [roles, role] = pick(one.role, () => { save.disabled = again.hidden = role() === one.role })
  const again = el('p', { class: 'small', hidden: true }, 'They have to sign in again.')
  const save = doing('Save', () => act({ what: 'setRole', id: one.id, role: role() }, done)())
  save.disabled = true
  const remove = button('Remove from the team', () => sure(`Remove ${one.email}?`, [['They are signed out at once', ''], ['Their own Tiptop stays as it is', ''], ...(own.invitations.some(other => other.by === one.email) ? [['Links they sent stop working', '']] : [])], 'Remove', { what: 'removeMember', id: one.id }))
  asking(...title, roles, el('div', { class: 'end' }, again, said(), save, remove, closer('Cancel')))
}
function invitationCard(one) {
  asking(face(one.email), el('h2', {}, one.email), el('p', {}, `Invited as ${ROLES[one.role]} by ${one.by === who.email ? 'you' : one.by}, ends ${day(one.ends)}.`), el('p', { class: 'small' }, 'With a new link the old one stops working.'), el('div', { class: 'end' }, said(),
    doing('Make a new link', () => sendInvitation(one.email, one.role)), button('Take it back', () => sure('Take the invitation back?', [['The link stops working', one.email]], 'Take it back', { what: 'takeBack', email: one.email })), closer('Cancel')))
}
const sure = (title, rows, words, what) => asking(el('h2', {}, title), el('div', { class: 'group' }, ...rows.map(([one, note]) => row(one, note))), el('div', { class: 'end' }, said(), doing(words, () => act(what, done)()), closer('Cancel')))

/* ---------- Cards ---------- */

function openCard(inside, kind = '') {
  card.className = kind
  card.replaceChildren(...[inside].flat())
  if (!card.open) card.showModal()
}
const closeCard = () => { if (card.open) card.close() }
function closer(words, kind = 'link') {
  const one = el('button', { type: 'button', class: kind }, words)
  one.onclick = closeCard
  return one
}
card.onclick = event => { if (event.target === card || event.target.closest('a:not([target])')) closeCard() }

/* ---------- Showing ---------- */

const wanted = () => { const [name, id] = location.hash.replace(/^#\/?/, '').split('/'); return [Object.hasOwn(PAGES, name) && maySee(name) ? name : 'home', id] }
/** Which page stands there, or null while the door does. Who looks, what it was drawn from, what the server last said and why it says nothing. `own` is the page's own data. */
let shown = null, who = null, own = null, drawn = '', board = null, silence = ''
/** What a page shows that doesn't show the board. */
const OWN = { insights: () => [numbers, silence], you: () => [who, counting], ...Object.fromEntries(Object.keys(DATA).map(name => [name, () => [own, silence]])) }

function frame() {
  const tabs = Object.entries(PAGES).filter(([name]) => name !== 'you' && maySee(name))
  const current = name => name === shown && { 'aria-current': 'page' }
  const menu = el('button', { type: 'button', class: 'burger', 'aria-label': 'Menu' }, icon('menu'))
  menu.onclick = () => openCard([...tabs.map(([name, words]) => el('a', { class: 'row', href: '#/' + name, ...current(name) }, el('div', {}, el('b', {}, words)))),
    el('a', { class: 'row', href: '#/you', ...current('you') }, face(who.email), el('div', {}, el('b', {}, PAGES.you), el('small', {}, who.email)))], 'menu')
  header.hidden = false
  header.replaceChildren(el('a', { class: 'brand', href: '#/home' }, ...logo('logo-small', [138, 116]), 'Tiptop Dashboard'),
    el('nav', { class: 'tabs', 'aria-label': 'Pages' }, ...tabs.map(([name, words]) => el('a', { href: '#/' + name, ...current(name) }, words))),
    el('a', { class: 'me', href: '#/you', 'aria-label': PAGES.you, ...current('you') }, face(who.email)), menu)
}

function inside(me) {
  const isNew = shown !== wanted()[0]
  who = me
  shown = wanted()[0]
  if (isNew) naming = null
  drawn = ''
  frame()
  main.className = isNew ? 'new' : ''
  document.title = (shown === 'home' ? '' : PAGES[shown] + ', ') + 'Tiptop Dashboard'
  draw()
  if (isNew && !wrong) main.querySelector('h1').focus({ preventScroll: true })
  wrong = ''
  look()
}

const SOURCES = { everybody: 'Mac versions', testers: 'Mac versions', stores: 'iPhone and Android testers', new: 'What’s new', runs: 'Tests', signer: 'Signer' }
/** When it last looked, and what gave no answer then. */
function looked() {
  if (shown === 'insights') return lookedInsights()
  if (OWN[shown] || !board?.at) return ''
  const missing = [...new Set(board.missing.map(name => SOURCES[name]))]
  const says = board.missing.length === Object.keys(SOURCES).length ? 'Nothing answered.' : missing.length ? 'No answer: ' + missing.join(', ') + '.' : ''
  return [`Looked ${when(board.at)}.`, silence, says].filter(Boolean).join(' ')
}
function draw() {
  if (!shown) return
  const fresh = document.getElementById('fresh')
  const line = looked()
  const now = JSON.stringify([shown, wanted()[1], !OWN[shown] && [releases, pressed, who.releaseKeys], OWN[shown] ? OWN[shown]() : { ...board, at: board?.at && 1 }, shown === 'server' && numbers?.server, board ? '' : silence])
  // Only what changed is drawn again, so the keyboard's place isn't lost.
  if (now === drawn && fresh) return void (fresh.textContent = line)
  const wasReleases = drawn.startsWith('["releases"')
  drawn = now
  const parts = (OWN[shown] || board?.at ? DRAW[shown](who, wanted()[1]) : [silence ? el('div', { class: 'middle' }, hero('No answer', silence, button('Try again', look, 'main'))) : hero('One moment', 'We’re looking.')]).filter(Boolean)
  const [stage, next] = [main.querySelector('.stage'), parts[0].querySelector('.stage')]
  if (wasReleases && stage && next) {
    // The devices glide, and the choice above them keeps the keyboard.
    next.childNodes.forEach((one, i) => { stage.childNodes[i].dataset.at = one.dataset.at })
    parts[0].querySelectorAll('.choice button').forEach((one, i) => main.querySelectorAll('.choice button')[i].setAttribute('aria-pressed', one.getAttribute('aria-pressed')))
    for (const name of ['.versus', '.act']) main.querySelector(name).replaceWith(parts[0].querySelector(name))
    main.querySelector('.news')?.remove()
    // Not after the first one: that may be a line about what went wrong.
    if (parts[1]) main.querySelector('.act').closest('.hero').after(parts[1])
    sayAloud()
    return void (fresh.textContent = line)
  }
  const key = shown === 'you' && document.activeElement?.closest('[data-key]')?.dataset.key
  main.replaceChildren(...(wrong ? [said()] : []), ...parts, el('p', { class: 'fresh soft small', id: 'fresh' }, line))
  // What is new about a passkey doesn't take the keyboard away from it.
  if (key) main.querySelector(`[data-key="${key}"] .link`)?.focus({ preventScroll: true })
  sayAloud()
}

let next
/** Asks what is new while somebody looks. This alone doesn't keep them signed in. */
async function look() {
  clearTimeout(next)
  if (!shown) return
  if (!document.hidden) {
    try {
      if (shown === 'insights') await askInsights()
      else if (shown === 'releases' || shown === 'home') [board] = await Promise.all([ask('board'), lookRelease()])
      else if (shown === 'server') {
        // Without its past the page still says how it is now.
        const past = askInsights().catch(() => {})
        board = await ask('board')
        await past
      } else if (shown === 'you') [board] = await Promise.all([ask('board'), lookReleasers()])
      else board = await ask('board')
      silence = ''
    } catch (error) {
      if (error.message === 'out' && shown) return show()
      silence = error.why
    }
    draw()
  }
  clearTimeout(next)
  next = setTimeout(look, (shown === 'insights' ? numbers : board?.at) ? (isMoving() ? 5000 : isWaiting() ? 10000 : 30000) : 2000)
}
// Also at the front door, where somebody may paste the link from an invitation.
addEventListener('hashchange', () => { if (shown || main.querySelector('.logo')) show().then(() => scrollTo(0, 0)) })
addEventListener('scroll', () => root.classList.toggle('scrolled', scrollY > 8), { passive: true })
document.addEventListener('visibilitychange', () => { if (!document.hidden) look() })

async function show() {
  const me = await ask('me').catch(error => ({ state: 'broken', why: error.why }))
  if (me.state === 'in') {
    who = me
    const name = wanted()[0]
    own = DATA[name] ? await ask(name).catch(error => { silence = error.why; return null }) : null
    return inside(me)
  }
  if (me.state === 'half') return half(me)
  if (me.state === 'broken') { wrong = me.why; return door('Tiptop Dashboard', '', button('Try again', show, 'main')) }
  const others = me.ways.map(through), ways = (...all) => el('div', { class: 'ways' }, ...all)
  if (invitation()) return door('Join the Tiptop team', 'Sign in with the address this link is for.' + (me.ways.includes('apple') ? ' With Apple, share your email.' : ''), ways(...others),
    el('p', { class: 'soft small' }, 'For people who help run Tiptop we keep their name, email address and role, and for 90 days a list of when they signed in and what they changed.'))
  door('Tiptop Dashboard', '', ways(withPasskey(), ...others))
}
// Back from Google or Apple, the browser may show the page as it was left, with the ring still turning.
addEventListener('pageshow', event => { if (event.persisted && main.querySelector('.busy')) show() })
show()
