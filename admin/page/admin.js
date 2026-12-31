'use strict'
const main = document.getElementById('main')
const nav = document.getElementById('nav')
const NAMES = { google: 'Google', apple: 'Apple' }
const HAPPENED = {
  firstSignIn: 'First sign-in', signedIn: 'Signed in', signedOut: 'Signed out', signedOutEverywhere: 'Signed out everywhere', passkeyAdded: 'Passkey added', passkeyRemoved: 'Passkey removed',
  codeAdded: 'Authenticator added', codeRemoved: 'Authenticator removed', recoveryMade: 'New recovery codes', recoveryUsed: 'Recovery code used', wayAdded: 'Sign-in added', wayRemoved: 'Sign-in removed',
  secondStepForgotten: 'Second step reset',
}
const WHY = {
  no: 'That didn’t work.', out: 'You’re signed out. Sign in again.', tooMany: 'Too many tries. Wait a few minutes.', provider: 'Google or Apple can’t be reached. Try again later.',
  last: 'This is the last one, so it stays.', full: 'You have too many passkeys. Remove one first.', passkeyFirst: 'Here you need a passkey.',
}

// Every text goes in as text, never as HTML.
function el(name, about, ...inside) {
  const one = document.createElement(name)
  for (const [key, value] of Object.entries(about || {})) key === 'class' ? (one.className = value) : key in one ? (one[key] = value) : one.setAttribute(key, value)
  one.append(...inside.filter(part => part != null && part !== false))
  return one
}
const date = time => new Date(time).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })

async function ask(path, body) {
  const answer = await fetch('/api/' + path, body === undefined ? {} : { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) }).catch(() => null)
  const says = await answer?.json().catch(() => ({})) ?? {}
  if (!answer?.ok) throw Object.assign(new Error(says.error), { why: WHY[says.error] || (answer ? 'That didn’t work.' : 'The server doesn’t answer.') })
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
async function makePasskey(question) {
  const wants = question.publicKey
  const made = await navigator.credentials.create({ publicKey: { ...wants, challenge: bytes(wants.challenge), user: { ...wants.user, id: bytes(wants.user.id) }, excludeCredentials: ids(wants.excludeCredentials) } })
  const { attestationObject, clientDataJSON } = made.response
  return ask('passkey', { name: '', passkey: { id: made.id, rawId: text(made.rawId), type: made.type, response: { attestationObject: text(attestationObject), clientDataJSON: text(clientDataJSON) } } })
}

let wrong = { '?no': 'That sign-in can’t open this page.', '?later': WHY.provider, '?busy': WHY.tooMany }[location.search] || ''
if (location.search) history.replaceState(null, '', '/')

// Google and Apple have rules for these buttons: their own mark, only their colours, these words, and the same size for both.
function through(provider, work) {
  const one = button('Continue with ' + NAMES[provider], work, provider)
  one.prepend(el('img', { src: { google: '/google.png', apple: '/apple.svg' }[provider], alt: '' }))
  return one
}
function button(words, work, kind) {
  const one = el('button', { type: 'button', class: kind || '' }, words)
  one.onclick = () => run(work, one)
  return one
}
async function run(work, one) {
  if (one) one.disabled = true
  wrong = ''
  try {
    await work()
  } catch (error) {
    wrong = error.why || (error.name === 'NotAllowedError' ? 'The passkey wasn’t used.' : error.name === 'InvalidStateError' ? 'This device already has a passkey for this page.' : 'That didn’t work.')
    await show()
  }
}
const said = () => wrong && el('p', { class: 'bad', role: 'alert' }, wrong)
function put(title, start, ...parts) {
  main.replaceChildren(...[...start, el('h1', { tabIndex: -1 }, title), ...parts].filter(Boolean))
  document.title = title === 'Tiptop Admin' ? title : title + ', Tiptop Admin'
  if (!wrong) main.querySelector('h1').focus()
}
/** Before somebody is in, and between: one quiet card in the middle. */
function door(title, ...parts) {
  shown = null
  nav.hidden = true
  main.className = 'door'
  put(title, [el('img', { class: 'icon', src: '/icon.svg', alt: '' })], el('div', { class: 'card' }, ...[said(), ...parts].filter(Boolean)))
}
function typed(words, name, work, more) {
  const field = el('input', { autocomplete: 'one-time-code', autocapitalize: 'characters', spellcheck: false, required: true, ...more })
  const form = el('form', {}, el('label', {}, words, field), el('button', { type: 'submit' }, name))
  form.onsubmit = event => { event.preventDefault(); run(() => work(field.value), form.lastChild) }
  return form
}
const codeField = work => typed('Code from your authenticator app', 'Continue', work, { inputMode: 'numeric' })

async function leave(provider) {
  location.href = (await ask('start', { provider })).to
}

function recovery(codes) {
  wrong = ''
  door('Your recovery codes', el('p', {}, 'If you lose your second step, one of these lets you set up a new one. Each works once. Keep them somewhere safe: they are shown only now.'),
    el('div', { class: 'codes' }, ...codes.map(code => el('code', {}, code))), button('I have kept them', show, 'main'))
}
function authenticator(made) {
  door('Your authenticator app', el('p', {}, 'Scan this, or type the key. Then type the code that the app shows.'),
    el('img', { class: 'key', src: 'data:image/png;base64,' + made.picture, alt: 'The key as a picture' }), el('code', {}, made.secret),
    codeField(async code => { const done = await ask('code', { code }); done.recovery ? recovery(done.recovery) : await show() }))
}

function half(me) {
  const stop = button('Not now', async () => { await ask('out', {}); await show() })
  if (me.mustSetUp) {
    return door('One more step', el('p', {}, 'Signing in here always takes a second step. With a passkey, a fingerprint or a look is enough from now on.'),
      me.passkey && el('p', {}, 'Then remove the passkey you lost, under “Your sign-in”.'),
      button('Make a passkey', async () => recovery((await makePasskey(await ask('setup', { what: 'addPasskey' }))).recovery), 'main'),
      me.role !== 'super' && !me.passkey && button('Use an authenticator app', async () => authenticator(await ask('setup', { what: 'addCode' }))), stop)
  }
  door('Second step', me.passkey && button('Use your passkey', async () => { await ask('second', { passkey: await usePasskey(await ask('second/ask', {})) }); await show() }, 'main'),
    me.code && codeField(async code => { await ask('second', { code }); await show() }),
    me.recovery && el('details', {}, el('summary', {}, 'I’ve lost it'), typed('One of your recovery codes', 'Continue', async code => { await ask('second', { recovery: code }); await show() })), stop)
}

/** Does something that needs a fresh proof, and gives $done what comes back. */
function act(what, done) {
  return async () => {
    const question = await ask('ask', what)
    const go = async proof => done(await ask('do', { do: what, proof }))
    if (!question.code) return go({ passkey: await usePasskey(question) })
    door('Is it you?', codeField(code => go({ code })), button('Not now', show))
  }
}

function yourSignIn(me) {
  const row = (words, soft, work, name) => el('div', { class: 'row' }, el('div', {}, el('p', {}, words), soft && el('p', { class: 'soft' }, soft)), work && button(name || 'Remove', work))
  return [
    el('section', { class: 'card' }, el('h2', {}, 'Passkeys'), ...me.passkeys.map(one => row(one.name, 'Since ' + date(one.made), act({ what: 'removePasskey', id: one.id }, show))),
      button('Add a passkey', act({ what: 'addPasskey' }, async question => { await makePasskey(question); await show() }))),
    el('section', { class: 'card' }, el('h2', {}, 'Other second steps'),
      // It doesn't sign a super admin in, so there is none to set up.
      me.code ? row('Authenticator app', '', act({ what: 'removeCode' }, show)) : me.role !== 'super' && row('Authenticator app', 'Not set up', act({ what: 'addCode' }, authenticator), 'Set up'),
      row('Recovery codes', me.recoveryLeft + ' left', act({ what: 'newRecovery' }, made => recovery(made.recovery)), 'Make new ones')),
    el('section', { class: 'card' }, el('h2', {}, 'Sign in with'), ...Object.keys(NAMES).map(provider => me.ways.includes(provider)
      ? row(NAMES[provider], '', act({ what: 'removeWay', provider }, show)) : row(NAMES[provider], 'Not added', act({ what: 'addWay', provider }, made => { location.href = made.to }), 'Add'))),
    el('section', { class: 'card' }, el('h2', {}, 'Signed in'), ...me.sessions.map(one => row(one.browser, one.isThis ? 'This one' : 'Last used ' + date(one.used))),
      button('Sign out', async () => { await ask('out', {}); await show() }), button('Sign out everywhere', async () => { await ask('out/everywhere', {}); await show() })),
    el('section', { class: 'card' }, el('h2', {}, 'What happened'), ...me.log.map(one => row(HAPPENED[one.what] || one.what, [NAMES[one.about] || one.about, date(one.at)].filter(Boolean).join(', ')))),
  ]
}

const PAGES = {
  releases: ['Releases', 'M10 13V3M6 7l4-4 4 4M3 12v5h14v-5'],
  tests: ['Tests', 'M4 10.5l4 4 8-9'],
  server: ['Server', 'M3 4h14v5H3zM3 11h14v5H3zM6 6.5h.01M6 13.5h.01'],
  signin: ['Your sign-in', 'M10 9a3 3 0 100-6 3 3 0 000 6M4 17c0-3.3 2.7-5.5 6-5.5s6 2.2 6 5.5'],
}
const wanted = () => { const name = location.hash.replace(/^#\/?/, ''); return Object.hasOwn(PAGES, name) ? name : 'releases' }
/** Which page stands there, or null while the door does. What it was drawn from, and what the server last said. */
let shown = null, drawn = '', board = null

function picture(path) {
  const make = name => document.createElementNS('http://www.w3.org/2000/svg', name)
  const [all, line] = [make('svg'), make('path')]
  all.setAttribute('viewBox', '0 0 20 20')
  all.setAttribute('aria-hidden', 'true')
  line.setAttribute('d', path)
  all.append(line)
  return all
}

function inside(me) {
  shown = wanted()
  nav.hidden = false
  nav.replaceChildren(el('div', { class: 'brand' }, el('img', { src: '/icon.svg', alt: '' }), 'Tiptop Admin'),
    ...Object.entries(PAGES).map(([name, [words, path]]) => el('a', { href: '#/' + name, ...(name === shown && { 'aria-current': 'page' }) }, picture(path), words)))
  main.className = shown === 'signin' ? 'narrow' : ''
  put(PAGES[shown][0], [said()], el('p', { class: 'soft small', id: 'fresh' }, shown === 'signin' ? me.email : ''), el('div', { id: 'body' }, ...(shown === 'signin' ? yourSignIn(me) : [])))
  wrong = drawn = ''
  draw()
  look()
}

const part = (...inside) => el('section', { class: 'card' }, ...inside)
const place = (words, says, soft) => el('div', { class: 'place' }, el('b', {}, words), el('span', {}, says), soft && el('span', { class: 'soft small' }, soft))
const points = news => news.groups.flatMap(group => [el('h3', {}, group.name), el('ul', {}, ...group.points.map(point => el('li', {}, point)))])
const version = (one, build) => one ? one.name + (build ? ' (' + one.build + ')' : '') : 'No answer'

const DRAW = {
  releases({ new: news, everybody, testers, signer }) {
    const [newest, ...older] = news
    // A name can come again with a higher build, so the number under both is what counts.
    const isTested = testers && testers.build > (everybody?.build || 0)
    const [kind, says] = !newest ? ['soft', 'No answer'] : isTested && testers.name === newest.version ? ['run', 'With testers'] : everybody?.name === newest.version ? ['ok', 'Everybody has it']
      : signer?.stopped ? ['soft', 'Built and held back'] : ['soft', 'Not with testers yet']
    const both = isTested && testers.name === everybody?.name
    return [el('div', { class: 'two' },
      part(el('p', { class: 'soft small' }, 'Newest version'), newest && el('p', { class: 'big' }, newest.version), el('p', { class: kind }, says), ...(newest ? points(newest) : [])),
      part(el('h2', {}, 'Who has what'), place('Mac, everybody', version(everybody, both)), place('Mac, testers', version(isTested ? testers : everybody, both)))),
    older.length > 0 && el('h2', { class: 'over' }, 'Older versions'),
    older.length > 0 && part(...older.map(one => el('details', {}, el('summary', {}, one.version), ...points(one))))]
  },
  tests({ runs }) {
    const KINDS = { CI: 'Mac, iPhone, Android, server', Windows: 'Windows', Release: 'All apps' }
    const word = run => run.status !== 'completed' ? (run.status === 'in_progress' ? ['run', 'Running'] : ['soft', 'Waiting for a machine'])
      : { success: ['ok', 'Passed'], failure: ['bad', 'Failed'], timed_out: ['bad', 'Took too long'], cancelled: ['soft', 'Stopped, a newer one replaced it'] }[run.result] || ['soft', 'Not needed']
    const changes = new Map()
    for (const run of runs) {
      const key = [run.kind === 'Release', run.merged, run.title].join()
      if (!changes.has(key)) changes.set(key, [])
      // The newest of each kind comes first and is the one that counts.
      if (!changes.get(key).some(other => other.kind === run.kind)) changes.get(key).push(run)
    }
    return [el('p', { class: 'soft' }, 'Each line is one change. GitHub builds the app and tries it on its own machines.'),
      part(...[...changes.values()].slice(0, 12).map(([first, ...more]) => el('div', { class: 'change' },
        el('div', {}, el('h3', {}, first.kind === 'Release' ? 'Shipping: all apps' : first.title),
          el('p', { class: 'soft small' }, (first.kind === 'Release' ? 'Release' : first.merged ? 'Tested again after the merge' : 'Before the merge') + ', ' + date(first.start))),
        el('div', { class: 'chips' }, ...[first, ...more].sort((a, b) => a.kind.localeCompare(b.kind)).map(run => {
          const [kind, says] = word(run)
          return el('a', { class: 'chip', href: 'https://github.com/BiskremMuhammad/tiptop-remote/actions/runs/' + Number(run.id), target: '_blank', rel: 'noreferrer' }, el('b', {}, KINDS[run.kind]), ' ', el('span', { class: kind }, says))
        }))))), !runs.length && el('p', { class: 'soft' }, 'No answer')]
  },
  server({ server, website, signer }) {
    const awake = signer && Date.now() - Date.parse(signer.time) < 26 * 3600 * 1000
    const one = (words, isGood, says, soft) => part(el('h2', {}, words), el('p', { class: 'big ' + (isGood ? 'ok' : 'bad') }, says), soft && el('p', { class: 'soft' }, soft))
    return [el('div', { class: 'three' },
      one('Tiptop server', server?.works, server?.works ? 'Working' : 'No answer', server?.works && 'Answers in ' + server.ms + ' milliseconds. Build ' + server.build.slice(0, 7)),
      one('Website', website, website ? 'Working' : 'No answer', 'tiptop.biskremer.com'),
      one('Signer', awake && !signer.stopped, !awake ? 'No answer' : signer.stopped ? 'Stopped' : 'Awake', signer && 'Last sign of life ' + date(signer.time)))]
  },
}

const SOURCES = { everybody: 'versions for everybody', testers: 'versions for testers', new: 'what is new', runs: 'tests', signer: 'signer' }
function draw() {
  if (!DRAW[shown]) return
  const fresh = document.getElementById('fresh')
  if (!board?.at) return void (fresh.textContent = 'Loading')
  fresh.textContent = 'Looked at ' + date(board.at) + (board.missing.length ? '. No answer: ' + board.missing.map(name => SOURCES[name]).join(', ') : '')
  // Only what changed is drawn again, so the keyboard's place isn't lost.
  const now = JSON.stringify({ ...board, at: 0 })
  if (now === drawn) return
  drawn = now
  document.getElementById('body').replaceChildren(...DRAW[shown](board).filter(Boolean))
}

let next
/** Asks what is new while somebody looks. This alone doesn't keep them signed in. */
async function look() {
  clearTimeout(next)
  if (!shown) return
  if (!document.hidden) {
    try {
      board = await ask('board')
      draw()
    } catch (error) {
      if (error.message === 'out' && shown) return show()
      const fresh = document.getElementById('fresh')
      if (DRAW[shown] && fresh) fresh.textContent = error.why
    }
  }
  clearTimeout(next)
  next = setTimeout(look, board?.at ? 30000 : 2000)
}
addEventListener('hashchange', () => { if (shown) show().then(() => scrollTo(0, 0)) })
document.addEventListener('visibilitychange', () => { if (!document.hidden) look() })

async function show() {
  const me = await ask('me').catch(error => ({ state: 'broken', why: error.why }))
  if (me.state === 'in') return inside(me)
  if (me.state === 'half') return half(me)
  if (me.state === 'broken') { wrong = me.why; return door('Tiptop Admin', button('Try again', show)) }
  door('Tiptop Admin', button('Use a passkey', async () => { await ask('signin', await usePasskey(await ask('signin/ask', {}))); await show() }, 'main'),
    el('p', { class: 'or' }, 'or'), ...me.ways.map(provider => through(provider, () => leave(provider))))
}
show()
