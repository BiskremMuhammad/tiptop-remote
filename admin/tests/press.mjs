// Presses "Release to everybody" and sees what the page then says and sends. Until the setup ran: presses "Release…" and the Mac's row on Home, on the real page in Chromium and WebKit, and sees the signer's window come up.
// node tests/press.mjs <folder with playwright-core> [folder of the page]. The signer here is a pretend one: nothing reaches the real one.
// CHROMIUM and WEBKIT name another browser than the one that belongs to this Playwright.
import { createRequire } from 'node:module'
import { existsSync, readFileSync } from 'node:fs'
import { extname, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
const { chromium, webkit } = createRequire(pathToFileURL(resolve(process.argv[2] || '.') + '/'))('playwright-core')
const here = new URL('..', import.meta.url).pathname, page = resolve(process.argv[3] || here + 'page') + '/'
const SIGNER = 'http://localhost:47201/?window'
// The page's real rules, with the line break of the source taken out.
const policy = /const POLICY: &str = "([^"]*)"/.exec(readFileSync(here + 'src/lib.rs', 'utf8'))[1].replace(/\\\n\s*/g, '')
const kinds = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.png': 'image/png' }
const me = { state: 'in', email: 'sam@gmail.com', role: 'super', ways: ['google'], passkeys: [], sessions: [], log: [], code: false, recoveryLeft: 10 }
const [old, fresh] = [{ name: '1.2.3', build: 1 }, { name: '1.2.4', build: 2 }]
const board = { at: Date.now(), missing: [], everybody: old, testers: fresh, stores: { iphone: null, android: null, runs: [] }, new: [{ version: '1.2.4', groups: [] }], runs: [],
  signer: { time: new Date().toISOString(), stopped: false }, server: { works: true, build: 'abc', ms: 1 }, website: true }

function must(is, what) {
  if (!is) throw new Error('Not so: ' + what)
  console.log('  ' + what)
}
async function look(browser, { platform = 'MacIntel', role = 'super', testers, hub = { state: 'off' }, more = {} }, path) {
  const context = await browser.newContext(), errors = [], asked = []
  await context.addInitScript(name => Object.defineProperty(navigator, 'platform', { get: () => name }), platform)
  await context.route('**/*', route => {
    const url = new URL(route.request().url())
    if (url.port === '47201') {
      const { referer, origin, cookie } = route.request().headers()
      // WebKit sends the field without anything in it.
      asked.push([url.href, referer || '', origin || '', cookie || ''])
      return route.fulfill({ contentType: 'text/html', body: 'pretend signer' })
    }
    if (url.pathname === '/api/me') return route.fulfill({ json: { ...me, role, ...more } })
    if (url.pathname.startsWith('/api/release')) {
      const body = route.request().postDataJSON()
      if (body) (hub.got ??= []).push([url.pathname, body])
      if (url.pathname === '/api/release/ask') return hub.no ? route.fulfill({ status: 409, json: { error: hub.no } }) : route.fulfill({ json: { publicKey: { challenge: 'eHk', rpId: 'admin.example.com', allowCredentials: [{ type: 'public-key', id: 'AQID' }], userVerification: 'required' } } })
      if (body) hub.state = 'going'
      return route.fulfill({ json: { state: hub.state, version: hub.version } })
    }
    if (url.pathname === '/api/board') return route.fulfill({ json: { ...board, testers } })
    const file = page + (url.pathname.slice(1) || 'index.html')
    if (!existsSync(file)) return route.fulfill({ status: 404 })
    return route.fulfill({ body: readFileSync(file), headers: { 'content-type': kinds[extname(file)], 'content-security-policy': policy, 'cross-origin-opener-policy': 'same-origin' } })
  })
  const tab = await context.newPage()
  tab.setDefaultTimeout(8000)
  tab.on('pageerror', error => errors.push(String(error)))
  await tab.goto('https://admin.example.com/#/' + path)
  await tab.locator('#fresh:not(:empty)').waitFor()
  return { context, tab, errors, asked }
}
async function opens({ context, tab, errors, asked }, what, press) {
  const coming = context.waitForEvent('page', { timeout: 8000 }).catch(() => null)
  await press()
  const popup = await coming
  await popup?.waitForLoadState()
  must(popup?.url() === SIGNER, `${what} opens the signer's window`)
  must(await popup.evaluate(() => opener === null && document.body.innerText === 'pretend signer'), 'it can’t reach back to the page')
  must(JSON.stringify(asked) === JSON.stringify([[SIGNER, '', '', '']]), 'nothing goes along')
  must(await tab.getByText('Go on in the small window').isVisible(), 'the page says where it goes on')
  must(!errors.length, 'no errors ' + errors)
  await context.close()
}

/** A passkey in the page itself: $no is the person who presses Cancel. */
const finger = tab => tab.evaluate(() => {
  const some = text => new TextEncoder().encode(text).buffer
  CredentialsContainer.prototype.get = async ({ publicKey }) => {
    window.asked = [publicKey.rpId, publicKey.userVerification, new TextDecoder().decode(publicKey.challenge), publicKey.allowCredentials.length]
    if (window.no) throw new DOMException('', 'NotAllowedError')
    return { id: 'AQID', rawId: new Uint8Array([1, 2, 3]).buffer, type: 'public-key', response: { authenticatorData: some('a'), clientDataJSON: some('c'), signature: some('s'), userHandle: null } }
  }
})
const version = { id: 'x1', name: '1.2.4', build: 2 }, more = { releaseKey: { name: 'Mac', key: 'AAAA', made: Date.now() } }
async function oneClick(browser) {
  const hub = { state: 'ready', version }, it = await look(browser, { testers: fresh, hub, more, platform: 'iPhone' }, 'releases/mac')
  const { tab, errors, context } = it, press = tab.getByRole('button', { name: 'Release to everybody' })
  await finger(tab)
  await tab.evaluate(() => { window.no = true })
  await press.click()
  await tab.getByText('Not released. It wasn’t confirmed.').waitFor()
  must(JSON.stringify(hub.got) === JSON.stringify([['/api/release/ask', { id: 'x1' }]]), 'without the finger nothing is sent')
  must(await press.evaluate(one => one === document.activeElement), 'the keyboard is at the button again')
  hub.no = 'another'
  await press.click()
  await tab.getByText('Another version waits now').waitFor()
  delete hub.no
  await tab.evaluate(() => { window.no = false })
  await press.click()
  await tab.getByText('Going out').waitFor()
  must(JSON.stringify(await tab.evaluate(() => window.asked)) === JSON.stringify(['admin.example.com', 'required', 'xy', 1]), 'the passkey gets exactly the server’s question')
  must(hub.got.at(-1)[0] === '/api/release' && hub.got.at(-1)[1].response.signature === 'cw' && !await press.count(), 'one finger, and it goes out')
  hub.state = 'out'
  await tab.getByText('Out for everybody').waitFor()
  must(await tab.locator('.versus > div').last().getByText('1.2.4').isVisible(), 'everybody has the new one')
  must(!it.asked.length && context.pages().length === 1, 'no window, nothing at localhost')
  must(!errors.length, 'no errors ' + errors)
  await context.close()

  for (const [about, words, what] of [[{ hub: { state: 'failed', version }, more }, 'It didn’t go out. Nobody got 1.2.4.', 'a failure says so'], [{ hub: { state: 'ready', version }, more, role: 'admin' }, 'Only super admins release.', 'an admin has no button'],
    [{ hub: { state: 'ready', version } }, 'You need a passkey for releasing first.', 'without the second passkey it says what is missing'], [{ hub: { state: 'nothing' }, more }, '1.2.4 isn’t ready to go out yet.', 'nothing waits, no button']]) {
    const one = await look(browser, { testers: fresh, ...about }, 'releases/mac')
    must(await one.tab.getByText(words).isVisible() && !await one.tab.getByRole('button', { name: /^Release/ }).count() && !one.errors.length, what)
    await one.context.close()
  }
  const you = await look(browser, { testers: fresh }, 'releases/mac')
  for (const [to, count] of [['you', 0], ['you/release', 1]]) {
    await you.tab.goto('https://admin.example.com/#/' + to)
    await you.tab.getByText('What happened').waitFor()
    must(await you.tab.getByRole('button', { name: 'Make one' }).count() === count, count ? 'the setup’s address offers the second passkey' : 'nobody else is asked to make one')
  }
  await you.context.close()
}

for (const kind of [chromium, webkit]) {
  console.log(kind.name())
  const browser = await kind.launch({ executablePath: process.env[kind.name().toUpperCase()] })
  try {
    await oneClick(browser)
    const release = await look(browser, { testers: fresh }, 'releases/mac')
    await release.tab.getByRole('button', { name: 'Release…' }).click()
    must(!release.asked.length, 'the first press only asks')
    await opens(release, 'Release', () => release.tab.getByRole('button', { name: 'Continue' }).click())
    const home = await look(browser, { testers: old }, 'home')
    await opens(home, 'the Mac’s row on Home', () => home.tab.getByRole('button', { name: 'Mac testers don’t have 1.2.4' }).click())

    const phone = await look(browser, { testers: fresh, platform: 'iPhone' }, 'releases/mac')
    await phone.tab.getByRole('button', { name: 'Release…' }).click()
    must(await phone.tab.getByText('Release on your Mac').isVisible() && !await phone.tab.getByText('Continue').count() && !phone.asked.length, 'a phone only says where to go')
    await phone.context.close()
    const admin = await look(browser, { testers: fresh, role: 'admin' }, 'releases/mac')
    must(await admin.tab.getByText('Only super admins release.').isVisible() && !await admin.tab.getByRole('button', { name: 'Release…' }).count(), 'an admin has no button')
    await admin.context.close()
  } finally {
    await browser.close()
  }
}
console.log('Good.')
