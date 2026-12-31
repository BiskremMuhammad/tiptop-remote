'use strict'
const main = document.getElementById('main')
const NAMES = { google: 'Google', apple: 'Apple' }
const HAPPENED = {
  firstSignIn: 'First sign-in', signedIn: 'Signed in', signedOut: 'Signed out', signedOutEverywhere: 'Signed out everywhere', passkeyAdded: 'Passkey added', passkeyRemoved: 'Passkey removed',
  codeAdded: 'Authenticator added', codeRemoved: 'Authenticator removed', recoveryMade: 'New recovery codes', recoveryUsed: 'Recovery code used', wayAdded: 'Sign-in added', wayRemoved: 'Sign-in removed',
  secondStepForgotten: 'Second step reset',
}
const WHY = {
  no: 'That didn’t work.', out: 'You’re signed out. Sign in again.', tooMany: 'Too many tries. Wait a few minutes.', provider: 'Google or Apple can’t be reached. Try again later.',
  last: 'This is the last one, so it stays.', full: 'You have too many passkeys. Remove one first.', passkeyFirst: 'A super admin needs a passkey.',
}

// Every text goes in as text, never as HTML.
function el(name, about, ...inside) {
  const one = document.createElement(name)
  for (const [key, value] of Object.entries(about || {})) key === 'class' ? (one.className = value) : key in one ? (one[key] = value) : one.setAttribute(key, value)
  one.append(...inside.filter(part => part != null))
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
function put(title, ...parts) {
  main.replaceChildren(el('h1', { tabIndex: -1 }, title), wrong && el('p', { class: 'bad', role: 'alert' }, wrong), ...parts.filter(Boolean))
  if (!wrong) main.firstChild.focus()
  if (title === 'Tiptop Admin') main.prepend(el('img', { class: 'icon', src: '/icon.svg', alt: '' }))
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
  put('Your recovery codes', el('p', {}, 'If you lose your second step, one of these lets you set up a new one. Each works once. Keep them somewhere safe: they are shown only now.'),
    el('div', { class: 'card' }, ...codes.map(code => el('code', {}, code))), button('I have kept them', show, 'main'))
}
function authenticator(made) {
  put('Your authenticator app', el('p', {}, 'Scan this, or type the key. Then type the code that the app shows.'),
    el('div', { class: 'card' }, el('img', { src: 'data:image/png;base64,' + made.picture, alt: 'The key as a picture' }), el('code', {}, made.secret),
      codeField(async code => { const done = await ask('code', { code }); done.recovery ? recovery(done.recovery) : await show() })))
}

function half(me) {
  const stop = button('Not now', async () => { await ask('out', {}); await show() })
  if (me.mustSetUp) {
    return put('One more step', el('p', {}, 'Signing in here always takes a second step. With a passkey, a fingerprint or a look is enough from now on.'),
      button('Make a passkey', async () => recovery((await makePasskey(await ask('setup', { what: 'addPasskey' }))).recovery), 'main'),
      me.role !== 'super' && button('Use an authenticator app', async () => authenticator(await ask('setup', { what: 'addCode' }))), stop)
  }
  put('Second step', me.passkey && button('Use your passkey', async () => { await ask('second', { passkey: await usePasskey(await ask('second/ask', {})) }); await show() }, 'main'),
    me.code && codeField(async code => { await ask('second', { code }); await show() }),
    me.recovery && el('details', {}, el('summary', {}, 'I’ve lost it'), typed('One of your recovery codes', 'Continue', async code => { await ask('second', { recovery: code }); await show() })), stop)
}

/** Does something that needs a fresh proof, and gives $done what comes back. */
function act(what, done) {
  return async () => {
    const question = await ask('ask', what)
    const go = async proof => done(await ask('do', { do: what, proof }))
    if (!question.code) return go({ passkey: await usePasskey(question) })
    put('Is it you?', codeField(code => go({ code })), button('Not now', show))
  }
}

function inside(me) {
  const row = (words, soft, work, name) => el('div', { class: 'row' }, el('div', {}, el('p', {}, words), soft && el('p', { class: 'soft' }, soft)), work && button(name || 'Remove', work))
  put('Your sign-in', el('p', { class: 'soft' }, me.email),
    el('section', { class: 'card' }, el('h2', {}, 'Passkeys'), ...me.passkeys.map(one => row(one.name, 'Since ' + date(one.made), act({ what: 'removePasskey', id: one.id }, show))),
      button('Add a passkey', act({ what: 'addPasskey' }, async question => { await makePasskey(question); await show() }))),
    el('section', { class: 'card' }, el('h2', {}, 'Other second steps'),
      me.code ? row('Authenticator app', '', act({ what: 'removeCode' }, show)) : row('Authenticator app', 'Not set up', act({ what: 'addCode' }, authenticator), 'Set up'),
      row('Recovery codes', me.recoveryLeft + ' left', act({ what: 'newRecovery' }, made => recovery(made.recovery)), 'Make new ones')),
    el('section', { class: 'card' }, el('h2', {}, 'Sign in with'), ...Object.keys(NAMES).map(provider => me.ways.includes(provider)
      ? row(NAMES[provider], '', act({ what: 'removeWay', provider }, show)) : row(NAMES[provider], 'Not added', act({ what: 'addWay', provider }, made => { location.href = made.to }), 'Add'))),
    el('section', { class: 'card' }, el('h2', {}, 'Signed in'), ...me.sessions.map(one => row(one.browser, one.isThis ? 'This one' : 'Last used ' + date(one.used))),
      button('Sign out', async () => { await ask('out', {}); await show() }), button('Sign out everywhere', async () => { await ask('out/everywhere', {}); await show() })),
    el('section', { class: 'card' }, el('h2', {}, 'What happened'), ...me.log.map(one => row(HAPPENED[one.what] || one.what, [NAMES[one.about] || one.about, date(one.at)].filter(Boolean).join(', ')))))
}

async function show() {
  const me = await ask('me').catch(error => ({ state: 'broken', why: error.why }))
  if (me.state === 'in') return inside(me)
  if (me.state === 'half') return half(me)
  if (me.state === 'broken') { wrong = me.why; return put('Tiptop Admin', button('Try again', show)) }
  put('Tiptop Admin', el('p', { class: 'soft' }, 'Sign in to go on.'), button('Use a passkey', async () => { await ask('signin', await usePasskey(await ask('signin/ask', {}))); await show() }, 'main'),
    ...me.ways.map(provider => button('Continue with ' + NAMES[provider], () => leave(provider))))
}
show()
