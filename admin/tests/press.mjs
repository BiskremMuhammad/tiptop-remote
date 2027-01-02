// Presses "Release to everybody" and sees what the page then says and sends, on the real page in Chromium and WebKit.
// node tests/press.mjs <folder with playwright-core> [folder of the page]. Nothing here reaches a real server.
// CHROMIUM and WEBKIT name another browser than the one that belongs to this Playwright.
import { createRequire } from 'node:module'
import { existsSync, readFileSync } from 'node:fs'
import { extname, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
const { chromium, webkit } = createRequire(pathToFileURL(resolve(process.argv[2] || '.') + '/'))('playwright-core')
const here = new URL('..', import.meta.url).pathname, page = resolve(process.argv[3] || here + 'page') + '/'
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
async function look(browser, { platform = 'MacIntel', role = 'super', testers, hub = { state: 'off' }, more = {}, seen = {} }, path) {
  const context = await browser.newContext(), errors = [], asked = []
  await context.addInitScript(name => Object.defineProperty(navigator, 'platform', { get: () => name }), platform)
  await context.route('**/*', route => {
    const url = new URL(route.request().url())
    if (url.hostname !== 'admin.example.com') {
      const { referer, origin, cookie } = route.request().headers()
      // WebKit sends the field without anything in it.
      asked.push([url.href, referer || '', origin || '', cookie || ''])
      return url.port === '47201' ? route.fulfill({ contentType: 'text/html', body: 'pretend signer' }) : route.abort()
    }
    if (more.door && url.pathname !== '/api/me' && url.pathname.startsWith('/api/')) {
      more.door.push([url.pathname, route.request().postDataJSON()])
      return route.fulfill({ json: url.pathname === '/api/start' ? { to: 'https://accounts.example.com/' } : { publicKey: { challenge: 'eHk', rpId: 'admin.example.com', userVerification: 'required' } } })
    }
    if (url.pathname === '/api/me') return route.fulfill({ json: { ...me, role, ...more } })
    if (url.pathname.startsWith('/api/releasekey')) {
      return more.counting ? route.fulfill({ json: more.counting }) : route.fulfill({ status: 502, json: {} })
    }
    if (url.pathname.startsWith('/api/release')) {
      const body = route.request().postDataJSON()
      if (body) (hub.got ??= []).push([url.pathname, body])
      if (url.pathname === '/api/release/ask') return hub.no ? route.fulfill({ status: 409, json: { error: hub.no } }) : route.fulfill({ json: { publicKey: { challenge: 'eHk', rpId: 'admin.example.com', allowCredentials: [{ type: 'public-key', id: 'AQID' }], userVerification: 'required' } } })
      if (body) hub.state = !url.pathname.endsWith('hold') ? 'going' : hub.state === 'out' ? 'takingBack' : 'holding'
      return route.fulfill({ json: { mac: hub.state === 'off' ? hub : { canHold: ['ready', 'out'].includes(hub.state), everybody: ['out', 'takingBack'].includes(hub.state) ? fresh : old, ...hub, got: undefined }, windows: hub.windows || { state: 'off' } } })
    }
    if (url.pathname === '/api/insights') return more.numbers ? route.fulfill({ json: more.numbers }) : route.fulfill({ status: 502, json: {} })
    if (url.pathname === '/api/testers') return route.fulfill({ json: more.people })
    if (url.pathname === '/api/passkey/name') {
      const { id, name } = route.request().postDataJSON(), one = [...more.passkeys, ...more.releaseKeys].find(key => key.id === id)
      if (name === 'no') return route.fulfill({ status: 404, json: { error: 'notHere' } })
      one.name = name
      return route.fulfill({ json: { name } })
    }
    if (url.pathname === '/api/board') return route.fulfill({ json: { ...board, testers, ...seen } })
    const file = page + (url.pathname.slice(1) || 'index.html')
    if (!existsSync(file)) return route.fulfill({ status: 404 })
    return route.fulfill({ body: readFileSync(file), headers: { 'content-type': kinds[extname(file)], 'content-security-policy': policy, 'cross-origin-opener-policy': 'same-origin' } })
  })
  const tab = await context.newPage()
  tab.setDefaultTimeout(8000)
  tab.on('pageerror', error => errors.push(String(error)))
  await tab.goto('https://admin.example.com/#/' + path)
  await tab.locator(more.door ? '.ways' : ['you', 'testers', 'insights'].includes(path) ? '#fresh' : '#fresh:not(:empty)').waitFor({ state: 'attached' })
  return { context, tab, errors, asked }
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
async function door(browser) {
  const out = { state: 'out', ways: ['google', 'apple'] }, named = tab => tab.locator('.ways button').evaluateAll(all => all.map(one => one.ariaLabel + (one.title === one.ariaLabel && !one.innerText ? '' : '!')).join())
  const more = { ...out, door: [] }, { tab, context, errors, asked } = await look(browser, { more }, '')
  must(await named(tab) === 'Use a passkey,Continue with Google,Continue with Apple', 'three signs in this order, each with its name')
  const places = () => tab.evaluate(() => JSON.stringify([...document.querySelectorAll('.ways button, h1')].map(one => { const { x, y, width, height } = one.getBoundingClientRect(); return [x, y, width, height].map(Math.round) })))
  const before = await places()
  await tab.evaluate(() => { CredentialsContainer.prototype.get = () => new Promise((_, no) => { window.cancel = () => no(new DOMException('', 'NotAllowedError')) }) })
  await tab.getByRole('button', { name: 'Use a passkey' }).click()
  await tab.waitForFunction(() => window.cancel)
  must(await tab.locator('.ways button:disabled').count() === 3 && await tab.locator('.own.busy .spin').count() === 1 && await tab.locator('.spin').count() === 1, 'the pressed one turns, and none can be pressed')
  await tab.waitForTimeout(300)
  must(await places() === before, 'nothing jumps')
  await tab.evaluate(() => window.cancel())
  await tab.getByText('The passkey wasn’t used. Try again.').waitFor()
  must(await tab.locator('.ways button:enabled').count() === 3 && !await tab.locator('.spin').count() && await places() === before, 'after Cancel it says so, and all three are there again in the same place')
  more.door.length = 0
  // In one go, because the page is gone a moment later.
  must(await tab.evaluate(() => { document.querySelector('.google').click(); return !!document.querySelector('.google.busy') && !document.querySelector('.said').innerText }), 'the one for Google turns, and the old words are gone')
  for (let i = 0; i < 40 && !asked.length; i++) await new Promise(done => setTimeout(done, 100))
  must(JSON.stringify(more.door) === '[["/api/start",{"provider":"google"}]]' && asked[0]?.[0] === 'https://accounts.example.com/' && !errors.length, 'and the way to Google is asked for ' + errors)
  await context.close()
  const invited = 'A'.repeat(43), join = await look(browser, { more: { ...out, door: [] } }, 'join/' + invited)
  must(await named(join.tab) === 'Continue with Google,Continue with Apple' && (await join.tab.locator('h1').innerText()) === 'Join the Tiptop team', 'an invitation has the two')
  await join.context.close()
}
async function names(browser) {
  const more = { passkeys: [{ id: 'AQID', name: 'Mac', made: Date.now() }, { id: 'BBBB', name: 'iPhone', made: Date.now() }], releaseKeys: [{ id: 'CCCC', name: 'Mac for releases', key: 'AAAA', made: Date.now() }], sessions: [{ isThis: true, browser: 'Firefox on Mac', passkey: 'Mac', made: 1, used: 1 }],
    log: [{ at: Date.now(), what: 'released', about: '1.2.3, with “Mac for releases”' }, { at: Date.now(), what: 'released', about: '1.2.2' }, { at: Date.now(), what: 'passkeyRenamed', about: '“Old” is now “Mac”' }, { at: Date.now(), what: 'signedIn', about: 'passkey, Firefox on Mac' }] }
  const { tab, context, errors } = await look(browser, { testers: fresh, more, hub: { state: 'nothing' } }, 'you')
  must(await tab.locator('.me').innerText() === 'S' && await tab.getByRole('link', { name: 'Your sign-in' }).count() === 1, 'top right is only the letter, and a screen reader hears what it is')
  const all = await tab.locator('#main').innerText()
  for (const words of ['You pressed “Release” for 1.2.3\n', '. With “Mac for releases”', 'for 1.2.2\n', '“Old” is now “Mac”', '. Passkey, Firefox on Mac', 'This one. With “Mac”']) must(all.includes(words), 'it says ' + words.trim())
  await tab.getByRole('button', { name: 'Rename iPhone' }).click()
  const field = tab.locator('.rename .field')
  must(await field.evaluate(one => one === document.activeElement && one.selectionEnd === one.value.length && one.value === 'iPhone'), 'the name is ready to be typed over')
  await tab.evaluate(() => look())
  must(await field.count() === 1, 'a look meanwhile takes nothing away')
  await field.fill(' ')
  must(await tab.getByRole('button', { name: 'Save' }).isDisabled(), 'no name is no name')
  await field.fill('no')
  await field.press('Enter')
  await tab.getByText('That isn’t there any more.').waitFor()
  must(await field.inputValue() === 'no', 'what went wrong stands there, and nothing typed is lost')
  await field.fill('<b>Pocket</b>')
  await field.press('Enter')
  await tab.getByText('<b>Pocket</b>').first().waitFor()
  must(await tab.getByRole('button', { name: 'Rename <b>Pocket</b>' }).evaluate(one => one === document.activeElement), 'saved as text, and the keyboard is where it was')
  await tab.getByRole('button', { name: 'Rename Mac for releases' }).click()
  await field.press('Escape')
  must(!await field.count(), 'Escape changes nothing')
  await tab.getByRole('button', { name: 'Remove Mac', exact: true }).click()
  must(await tab.locator('dialog h2').innerText() === 'Remove “Mac”?', 'it asks with the name before it removes one')
  must(!errors.length, 'no errors ' + errors)
  await context.close()

  const on = (state, number) => ({ state, ...(number && { number }) }), people = { isListOnline: true, testers: [{ email: 'maya@example.com', made: Date.now(), on: { mac: on('done', 'a'.repeat(32)), iphone: on('wanted') } }, { email: 'li@example.com', made: Date.now(), on: { mac: on('wanted'), android: on('leaving') } }] }
  const team = await look(browser, { testers: fresh, more: { people } }, 'testers')
  for (const words of ['2 things are left for you.', 'Link ready', 'No test versions yet', 'Add at Apple', 'Remove at Google']) must((await team.tab.locator('#main').innerText()).includes(words), 'testers: ' + words)
  await team.tab.getByRole('button', { name: 'Add at Apple' }).click()
  must(await team.tab.getByRole('link', { name: 'Open App Store Connect' }).getAttribute('href') === 'https://appstoreconnect.apple.com/', 'the step leads to the store')
  people.isListOnline = false
  await team.tab.reload()
  await team.tab.getByText('Not known right now').waitFor()
  must(!await team.tab.getByText('No test versions yet').count(), 'when the website doesn’t answer, it doesn’t say none')
  must(!/signer/i.test(await team.tab.locator('#main').innerText()) && !team.errors.length, 'no word about a signer, no errors ' + team.errors)
  await team.context.close()
}
/** What the count says after some nights. The newest is of this morning, so it is about yesterday. */
function counted(news, more = {}) {
  const day = ago => new Date(Date.now() - ago * 86400000).toISOString().slice(0, 10), kinds = { mac: 5, iphone: 'under 5', android: 'under 5', windows: 'under 5' }
  const nights = news.map((one, i) => ({ day: day(news.length - 1 - i), accounts: 20 + i, new: one, people: 9, people30: 12, kinds })).filter(one => one.new !== 'missing')
  return { server: { at: Date.now(), since: Date.now() - 9e8, works: true, today: 10, days: [{ day: 10, looks: 9, good: 9, ms: 80 }], now: { looks: 9, good: 9 }, unseen: 0, outages: [], before: null },
    use: { nights, night: { at: Date.now() / 1000, kinds: { mac: 5, iphone: 4, android: 0, windows: 1 }, kinds30: { mac: 6, iphone: 4, android: 3, windows: 2 } }, today: { at: Date.now() / 1000, accounts: 41, new: 2, people: 6, kinds: { mac: 3, iphone: 0, android: 0, windows: 0 } }, ...more } }
}
/** A finished week of the devices that share, as the server tells it. Made up. */
const WEEK = { isUnchecked: false, notes: 84, first: 9, opened: 452, worked: 440, lost: [9, 7], failed: { noAnswer: [6, 5], line: [3, 3], notAllowed: [0, 0], noPicture: [0, 0], pin: [2, 2], version: [0, 0], other: [1, 1] },
  groups: [{ kind: 'mac', notes: 19, opened: 104, worked: 101 }, { kind: 'windows', notes: 10, opened: 50, worked: 48 }, { kind: 'ios', notes: 41, opened: 216, worked: 212 }, { kind: 'android', notes: 14, opened: 82, worked: 79 }],
  picture: [30, 27, 9, 4], rougher: [64, 6, 0], days: [14, 17, 33, 20], session: [13, 27, 21, 9], line: [34, 22, 14], computers: [48, 27], app: [61, 16, 5, 2], used: { clipboard: 45, files: 18, secondDisplay: 21, keyMapping: 14, dictation: 7, zoom: 36 } }
const LATER = { day: '2027-05-31', month: 96, isFalse: false, last: WEEK, weeks: [[1870, 142, 101], null, [3420, 231, 158], [6840, 427, 268], [7480, 440, 285]].map((time, i) => ({ day: ['2027-05-03', '2027-05-10', '2027-05-17', '2027-05-24', '2027-05-31'][i], time })) }
const SMALL = { day: '2027-01-04', month: null, isFalse: false, weeks: [{ day: '2027-01-04', time: [255, 16, 14] }], last: { ...WEEK, notes: 6, first: 6, opened: 17, worked: 16, lost: [0, 0], failed: { ...Object.fromEntries(Object.keys(WEEK.failed).map(why => [why, [0, 0]])), noAnswer: [1, 1] }, groups: [],
  picture: [2, 2, 1, 0], rougher: [5, 0, 0], days: [1, 2, 2, 1], session: [2, 2, 1, 0], line: [3, 1, 1], computers: [4, 2], app: [6, 0, 0, 0], used: { clipboard: 3, files: 1, secondDisplay: 0, keyMapping: 0, dictation: 0, zoom: 2 } } }
const TROUBLE = { ...LATER, last: { ...WEEK, opened: 390, worked: 355, lost: [14, 6], failed: { noAnswer: [19, 12], line: [8, 7], notAllowed: [1, 1], noPicture: [2, 2], pin: [3, 3], version: [1, 1], other: [1, 1] }, groups: [{ kind: 'mac', notes: 24, opened: 88, worked: 84 }, { kind: 'ios', notes: 41, opened: 186, worked: 178 }, { kind: 'others', notes: 19, opened: 116, worked: 93 }], picture: [20, 24, 11, 6], rougher: [43, 12, 6], days: [23, 24, 25, 12] } }
async function isItGood(browser) {
  const see = async (good, test) => {
    const one = await look(browser, { testers: fresh, more: { numbers: { ...counted([null, 3]), good } } }, 'insights')
    await test(one.tab, async (of, words, what) => { const all = (await one.tab.locator(of).allInnerTexts()).join(' | ').replace(/\s+/g, ' '); must(words.test(all), what + (words.test(all) ? '' : ': ' + all)) })
    const odd = /.{0,30}\b(NaN|undefined|null|Infinity)\b/.exec(await one.tab.locator('#main').innerText())
    must(!odd && !one.errors.length, 'no errors ' + [odd?.[0], ...one.errors].filter(Boolean))
    await one.context.close()
  }
  const change = (more, all = LATER) => ({ ...all, last: { ...all.last, ...more } })
  await see(null, async tab => must(!/Is it good|share/.test(await tab.locator('#main').innerText()), 'without a week the page says nothing of it'))
  await see(LATER, async (tab, says) => {
    await says('.uses', /31 May to 6 June, from 84 devices that share, 9 for the first time/, 'which week, and from how many')
    await says('.fix', /Nothing urgent It works well That week reached every goal of this part\./, 'all goals reached')
    await says('.asks', /97 of 100 openings worked.*57 of 70 devices Connection lost 2 of 100, on 7 devices .*iPhone and iPad 98 of 100/, 'the numbers of the week')
    await says('[data-span=session]', /Average session 17 min 1 min more than the week before/, 'a session')
    await says('[data-span=day]', /26 min on a day they used it As the week before/, 'a day')
    await tab.locator('[data-span=total]').click()
    must(await tab.locator('[data-span=total]').evaluate(one => one === document.activeElement), 'the keyboard stays at the button')
    await says('.times', /125 hours of those who share 11 hours more than the week before Total time, each week.*Not known/, 'the sum, and a week nobody knows')
    await tab.locator('.times .above .link').click()
    await says('.times table', /31 May 125 hours .*10 May Not known 3 May 31 hours/, 'the table says the same')
    const starts = await tab.locator('.times table tr').evaluateAll(all => all.map(one => { const last = document.createRange(); last.selectNodeContents(one.lastChild); return Math.round(last.getBoundingClientRect().x) }))
    must(new Set(starts).size === 1, 'the heading begins right above its values')
    await says('.rank', /Where Same network 34 Another network 22 Both 14/, 'only what an app can know of where')
    await says('.asks', /Mostly from a phone or tablet/, 'from what')
  })
  await see(SMALL, async (tab, says) => {
    await says('.fix', /Too early to say It needs at least 100 openings/, 'a small week is not judged')
    must(await tab.locator('.stamp.early').count() === 4 && !await tab.locator('.stamp.good, .stamp.bad').count(), 'nowhere')
    await says('.asks', /16 of 17 openings worked.*Connection lost 0 of 16 .*Why the other one failed The computer didn’t answer 1 .*The first week.*four weeks Not known/, 'and has its real numbers')
    must(!/by device|From|Mostly/.test((await tab.locator('.asks').allInnerTexts()).join()), 'nothing by kind of device without groups')
  })
  await see(TROUBLE, async (tab, says) => {
    await says('.fix', /Fix this first The computer didn’t answer 5 of 100 openings fail because of it, on 12 devices\./, 'the common reason comes first')
    await says('.rank', /Others 80 of 100/, 'a group of others')
  })
  const lost = [20, 5], fix = (more, words, what) => see(change(more), (_, says) => says('.fix', words, what))
  await fix({ lost }, /Fix this first Connections get lost 5 of 100 connections end that way, on 5 devices\./, 'lost connections come first from 5 devices on')
  await fix({ lost: [20, 4] }, /Nothing urgent It works well More connections got lost than the goal allows, but on fewer than 5 devices\./, 'and below that it says so')
  await see(change({ lost: [14, 1] }), (_, says) => says('.facts', /Connection lost over 3 of 100, on 1 device /, 'a goal just missed doesn’t look reached'))
  await fix({ lost: [13, 9] }, /reached every goal/, 'and one just reached is reached')
  await fix({ worked: 438 }, /Openings fail|The computer/, 'nor is 96.9 already 97')
  await fix({ lost, picture: [10, 10, 30, 20] }, /The picture comes late On 50 of 70/, 'late comes before lost')
  await see(change({ rougher: [0, 0, 0] }), async (tab, says) => {
    must(!/Is the picture good|sharp/.test(await tab.locator('#main').innerText()), 'as long as no app tells how sharp it was, the page doesn’t speak of it')
    await says('.fix', /reached every goal of this part/, 'nor is it a goal')
  })
  await fix({ rougher: [41, 19, 10] }, /The picture gets less sharp On 29 of 70/, 'less sharp')
  await fix({ days: [40, 20, 14, 10] }, /Too few use it often 24 of 84/, 'not often')
  await fix({ worked: 430, failed: { ...SMALL.last.failed, line: [9, 4] } }, /Openings fail 5 of 100\. No reason is common/, 'no common reason')
  await see(change({ rougher: [0, 0, 0], picture: [0, 0, 0, 0] }), async (tab, says) => {
    must(!/Is the picture good/.test(await tab.locator('#main').innerText()), 'what no app can tell isn’t asked')
    await says('.asks', /every goal that we could measure.*2 seconds Not known/, 'and isn’t a goal that was reached')
  })
  await see(change({ groups: [{ kind: 'mac', notes: 30, opened: 200, worked: 196 }, { kind: 'others', notes: 54, opened: 252, worked: 244 }] }), async tab => must(!/Mostly|alike/.test(await tab.locator('#main').innerText()), 'others can be phones or computers, so nothing is said'))
  const nobody = { ...SMALL.last, opened: 0, worked: 0, failed: LATER.last.failed, picture: [0, 0, 0, 0], rougher: [0, 0, 0], days: [6, 0, 0, 0], session: [0, 0, 0, 0], line: [0, 0, 0], computers: [0, 0] }
  nobody.failed = Object.fromEntries(Object.keys(nobody.failed).map(why => [why, [0, 0]]))
  await see({ ...SMALL, weeks: [{ day: '2027-01-04', time: [0, 0, 0] }], last: nobody }, (_, says) => says('.asks', /Nobody opened a computer that week\..*Average session Not known.*0 hours/, 'a week without an opening'))
  await see({ ...LATER, isFalse: true, last: null }, (_, says) => says('.lone', /can’t be trusted/, 'false ones have no numbers'))
  await see({ ...LATER, last: null }, (_, says) => says('.lone', /No numbers for that week The numbers didn’t come, or fewer than 5 devices/, 'a week without numbers'))
  await see(change({ isUnchecked: true }), (_, says) => says('.uses', /We couldn’t check if some are false/, 'it says when nobody could compare'))
}
async function insights(browser) {
  const open = (numbers, path = 'insights') => look(browser, { testers: fresh, more: { numbers } }, path)
  const few = await open(counted([null, 3, 1, 'missing', null, 2])), { tab } = few, text = of => tab.locator(of).innerText(), figure = async id => (await text(`[data-is=${id}]`)).split('\n').filter(Boolean)
  must((await figure('people')).join() === 'People online,6,Yesterday: 9', 'a day that isn’t over is never fewer than yesterday')
  must((await figure('fresh')).join() === 'New people,2,As many as yesterday' && (await figure('all'))[1] === '41', 'new and all people')
  must((await figure('mac')).join() === '3,Mac' && (await figure('iphone'))[0] === '0', 'a kind shows today’s number, and 0 is 0')
  must((await text('.marks')).includes('Not known') && (await text('.marks')).includes('Today so far') && await tab.locator('.gone').count() === 1 && await tab.locator('.far').count() === 1, 'a night that is missing is a dash, and today an outline')
  await tab.getByRole('button', { name: 'Table' }).click()
  must(/Today so far\s+6/.test(await text('.plot table')) && /Not known/.test(await text('.plot table')), 'the table says the same')
  must(await tab.evaluate(() => document.activeElement.textContent) === 'Chart', 'and the keyboard stays there')
  await tab.getByRole('button', { name: 'Chart' }).click()
  await tab.locator('[data-by=month]').click()
  must((await figure('people')).join() === 'People online,12,The day before: not known' || (await figure('people')).join() === 'People online,12,As many as the day before', '30 days end with the last night')
  await tab.locator('[data-is=fresh]').click()
  await tab.locator('.curve .far').first().waitFor({ state: 'attached' })
  must(/At least\. A day in it isn’t known\./.test(await text('.marks')), 'a least is an outline, and says why')
  must((await figure('fresh')).join() === 'New people,At least 6,2 days not known' && (await figure('windows'))[0] === '2', 'a sum with missing nights is a least, and a kind has its 30 days')
  await tab.locator('[data-is=iphone]').click()
  must((await text('.plot h2')) === 'iPhone and iPad, each day' && (await text('.marks')).includes('Under 5. We don’t keep it closer, so nobody can be recognised.') && !(await text('.plot')).includes('Today'), 'the history of a kind says under 5, and nothing of today')
  must(await tab.locator('[data-is=iphone]').evaluate(one => one === document.activeElement), 'the keyboard stays where it was')
  must(!/Mac app|GitHub|up\?/.test(await text('#main')) && /^Counted today, ..:... About four times a day\.$/.test(await text('#fresh')) && !await tab.locator('.count').count() && !few.errors.length, 'no downloads and no server here, no errors ' + few.errors)
  await few.context.close()
  const whole = await open(counted([null, 3, 1, 4, 0, 2], { today: null }))
  must((await whole.tab.locator('[data-is=people]').innerText()).includes('9') && !/today so far|yesterday/i.test(await whole.tab.locator('.plot').innerText()), 'before the first count of a day, the day before says which one it is')
  await whole.tab.locator('[data-by=month]').click()
  must(/\b10\b/.test(await whole.tab.locator('[data-is=fresh]').innerText()), 'new in 30 days is the sum of the nights')
  await whole.context.close()
  for (const [use, words] of [[{ nights: [] }, 'Counting began today.'], [{ nights: [], today: null, night: null }, 'The server doesn’t tell us its numbers right now.']]) {
    const one = await open(counted([], use))
    must((await one.tab.locator('#main').innerText()).includes(words) && !/NaN|undefined|null/.test(await one.tab.locator('#main').innerText()) && !one.errors.length, words)
    await one.context.close()
  }
  const group = (weeks, people, two, online) => ({ weeks, people, two, online, phone: 0 }), weeks = async (week, month) => {
    const one = await open(counted([null, 2], { week: { day: '2027-01-08', week, month } })), says = (await one.tab.locator('.stay').allInnerTexts()).map(text => text.split('\n').filter(Boolean).slice(1).join(', '))
    must(!one.errors.length && (await one.tab.locator('.count').innerText()).includes('last on 8 Jan') && !/came back/.test(await one.tab.locator('#main').innerText()), 'the week says its day')
    await one.context.close()
    return says.join('; ')
  }
  must(await weeks(group(1, 36, 30, 'all but a few'), null) === '30 of 36, who joined a week ago; All but a few, of 36 who joined a week ago; Too few people, It needs at least 5 who joined a month ago.', 'new people: a number, a word, or too few')
  must(await weeks(group(4, 9, 0, 9), group(2, 6, 0, 'some')) === '0 of 9, who joined 1 to 5 weeks ago; 9 of 9, who joined 1 to 5 weeks ago; Some, of 6 who joined 1 to 2 months ago', 'weeks that were counted together say so')
  const none = await open({ ...counted([]), use: null })
  must(/isn’t counted yet/.test(await none.tab.locator('#main').innerText()), 'without a count it says so')
  await none.context.close()
  const server = await open(counted([]), 'server')
  await server.tab.getByText('Is the server up?').waitFor()
  must(await server.tab.getByText('Is it quick?').count() === 1 && !server.errors.length, 'the server’s past is on its page')
  await server.context.close()
  const alone = await open(undefined, 'server')
  must(await alone.tab.getByText('Everything works').count() === 1 && !alone.errors.length, 'and without its past the page still says how it is')
  await alone.context.close()
}
const version = { id: 'x1', name: '1.2.4', build: 2 }, more = { releaseKeys: [{ id: 'CCCC', name: 'Mac', key: 'AAAA', made: Date.now() }] }
const spki = last => 'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE' + 'A'.repeat(78) + last + '=='
/** The card "Only for releasing" in each state. */
const KEYS = [['CCCC', 'Mac', 'MacMac11'], ['DDDD', 'Windows PC', 'PcPcPc22'], ['EEEE', 'Android', 'Android3']].map(([id, name, last], i) => ({ id, name, key: spki(last), made: Date.parse('2026-12-30T10:12:00') + i * 2e8 }))
const counts = (state, keys, more = {}) => ({ state, others: 0, released: [], keys: Object.fromEntries(keys.map((how, i) => [KEYS[i].id, how])), ...more })
async function releasers(browser) {
  const open = async (number, counting, set = {}) => {
    const more = { isReleaseSetUp: true, releaseKeys: KEYS.slice(0, number), counting, ...set }
    const one = await look(browser, { testers: fresh, more, hub: { state: 'nothing' } }, set.path || 'you')
    await one.tab.getByText('What happened').waitFor()
    const card = one.tab.locator('section', { has: one.tab.getByRole('heading', { name: 'Only for releasing' }) })
    if (counting) await card.locator('.dot, .row >> nth=0').first().waitFor()
    await one.tab.waitForTimeout(150)
    return { ...one, card, more, says: async () => (await card.innerText()).replace(/\s+/g, ' '), links: async name => (await card.locator(`[data-key="${name}"] .link`).allInnerTexts()).join() }
  }
  const close = async one => { must(!one.errors.length, 'no errors ' + one.errors); await one.context.close() }

  const before = await open(1, counts('one', ['counts']))
  must(/Mac Added 30 Dec( 2026)?, 10:12 Can release It is the only one that can release\. Rename Want another one\? The signer on your Mac needs its update first\.$/.test(await before.says()) && !await before.card.getByRole('button', { name: 'Make one' }).count(), 'with the signer from before the one that works is there, and nothing leads to a dead end')
  await close(before)
  const one = await open(1, counts('list', ['counts']))
  must(await one.links('CCCC') === 'Rename' && /only one that can release\. Is the device lost\? Make another one, add it on your Mac, then take this one away there\./.test(await one.says()) && await one.card.getByRole('button', { name: 'Make one' }).count() === 1, 'the only one that works can’t be removed and says why, and another one can be made')
  await close(one)
  const silent = await open(2, null)
  must(/Not known right now GitHub doesn’t say which ones can release\./.test(await silent.says()) && await silent.links('CCCC') === 'Rename', 'when GitHub doesn’t answer it says so, and nothing can be removed')
  await close(silent)

  const two = await open(2, counts('list', ['counts', 'notYet'])), { tab, card } = two
  must(/Windows PC Added [^.]* Can’t release yet Next: add it on your Mac\. Show how Rename Remove/.test(await two.says()) && await card.locator('.dot.bad').count() === 1, 'a new one is told apart, with the one next step')
  await card.getByRole('button', { name: 'Show how' }).click()
  const dialog = tab.locator('dialog')
  must(/^Add “Windows PC” on your Mac/.test(await dialog.innerText()) && await dialog.locator('code').innerText() === 'https://admin.example.com ' + KEYS[1].key, 'the step has the line for the Mac')
  await dialog.getByRole('button', { name: 'Done' }).click()
  await card.getByRole('button', { name: 'Rename Windows PC' }).click()
  await card.locator('.field').fill('Office')
  two.more.counting = counts('list', ['counts', 'counts'])
  await tab.evaluate(() => look())
  must(await card.locator('.field').inputValue() === 'Office', 'what somebody types stays while the Mac takes it')
  await card.locator('.field').press('Escape')
  await tab.evaluate(() => look())
  await card.getByRole('button', { name: 'Remove Mac' }).waitFor()
  must(/Mac Added [^.]* Can release Rename Remove Windows PC Added [^.]* Can release It shows that it works at your next release\. Keep the other one until then\. Rename Remove/.test(await two.says()), 'by itself it then says that both count, and that the new one has shown nothing yet')

  two.more.counting = { ...two.more.counting, released: ['DDDD'] }
  await tab.evaluate(() => look())
  must(!/It shows/.test(await two.says()), 'after a release with it that sentence is gone')

  await card.getByRole('button', { name: 'Remove Windows PC' }).click()
  must(/Remove “Windows PC”\? This only takes it off this page To shut it out, start the setup on your Mac with “releasing remove”\. There it ends in PcPcPc22 Is the device lost\? Then do that on your Mac right away\. Remove its passkey for signing in here too, and sign it out\./.test((await dialog.innerText()).replace(/\s+/g, ' ')), 'removing says that only the Mac shuts it out')
  await close(two)

  const three = await open(3, counts('list', ['gone', 'counts', 'notYet'], { others: 1 }))
  must(/Three at most Mac .* Can’t release any more It was taken away on your Mac\. Remove it here too\..* One more can release Not on this page\. Your Mac can take it away\.$/.test(await three.says()) && await three.links('CCCC') === 'Rename,Remove' && await three.links('DDDD') === 'Rename' && !await three.card.getByRole('button', { name: 'Make one' }).count(), 'one that the Mac took away, one that nobody here knows, and three at most')
  await close(three)
  const first = await open(1, { state: 'off' }, { isReleaseSetUp: false })
  must(await first.links('CCCC') === 'Rename,Remove' && await first.card.getByText('Line for the setup').count() === 1 && !await first.card.locator('.dot').count(), 'before the setup it is as it was')
  await close(first)
}
async function oneClick(browser) {
  const hub = { state: 'ready', version }, it = await look(browser, { testers: fresh, hub, more, platform: 'iPhone' }, 'releases/mac')
  const { tab, errors, context } = it, press = tab.getByRole('button', { name: 'Release to everybody' })
  await finger(tab)
  await tab.evaluate(() => { window.no = true })
  await press.click()
  await tab.getByText('Not released. It wasn’t confirmed.').first().waitFor()
  must(JSON.stringify(hub.got) === JSON.stringify([['/api/release/ask', { for: 'mac', id: 'x1' }]]), 'without the finger nothing is sent')
  must(await press.evaluate(one => one === document.activeElement), 'the keyboard is at the button again')
  hub.no = 'another'
  await press.click()
  await tab.getByText('Another version waits now').first().waitFor()
  hub.state = 'failed'
  await tab.evaluate(() => look())
  must(await tab.getByText('It didn’t go out.').first().isVisible() && !await tab.locator('#main').getByText('Another version waits now').count(), 'an old line goes when something else is so')
  hub.state = 'ready'
  await tab.evaluate(() => look())
  delete hub.no
  await tab.evaluate(() => { window.no = false })
  await press.click()
  await tab.getByText('Going out').first().waitFor()
  must(JSON.stringify(await tab.evaluate(() => window.asked)) === JSON.stringify(['admin.example.com', 'required', 'xy', 1]), 'the passkey gets exactly the server’s question')
  must(hub.got.at(-1)[0] === '/api/release' && hub.got.at(-1)[1].response.signature === 'cw' && !await press.count(), 'one finger, and it goes out')
  must(await tab.getByText('Before: 1.2.3').isVisible(), 'the number has moved over, and the one from before stands below it')
  hub.state = 'out'
  await tab.getByText('Out for everybody').first().waitFor()
  must(await tab.locator('#aloud').textContent() === 'Out for everybody', 'a screen reader hears it')
  must(await tab.locator('.versus > div').last().getByText('1.2.4').isVisible(), 'everybody has the new one')
  await tab.getByRole('button', { name: 'Take back…' }).click()
  must(await tab.evaluate(() => document.activeElement.textContent) === 'Cancel' && hub.got.at(-1)[0] === '/api/release', 'Take back asks first, and the keyboard is on Cancel')
  await tab.getByRole('button', { name: 'Take back', exact: true }).click()
  await tab.getByText('Taking it back').first().waitFor()
  must(JSON.stringify(hub.got.at(-1)) === JSON.stringify(['/api/release/hold', { for: 'mac', id: 'x1' }]), 'it goes out as a hold')
  hub.state = 'back'
  await tab.getByText('Taken back').first().waitFor()
  hub.state = 'ready'
  await tab.reload()
  await tab.getByRole('button', { name: 'Hold…' }).click()
  await tab.getByRole('button', { name: 'Hold', exact: true }).click()
  await tab.getByText('Holding').first().waitFor()
  hub.state = 'held'
  await tab.getByText('Testers keep it. The next version can go out.').first().waitFor()
  must(!await tab.locator('.act button').count(), 'what is held has no way back')
  must(!it.asked.length && context.pages().length === 1, 'no window, nothing at localhost')
  must(!errors.length, 'no errors ' + errors)
  await context.close()

  for (const [about, words, what] of [[{ hub: { state: 'failed', version, canHold: true, hasMail: true }, more }, 'It didn’t go out. GitHub’s mail says why.', 'a failure says so'], [{ hub: { state: 'ready', version, canHold: true, holdFailed: true }, more, no: 1 }, 'It isn’t held.', 'a hold that failed says so'], [{ hub: { state: 'ready', version }, more, role: 'admin' }, 'Only super admins release.', 'an admin has no button'],
    [{ hub: { state: 'ready', version } }, 'Releasing is set up on the Mac first.', 'without the second passkey it says what is missing'], [{ hub: { state: 'nothing' }, more }, 'What’s new in 1.2.4', 'nothing waits, no button']]) {
    const one = await look(browser, { testers: fresh, ...about }, 'releases/mac')
    must(await one.tab.getByText(words).first().isVisible() && await one.tab.getByRole('button', { name: /^Release/ }).count() === (about.no || 0) && !one.errors.length, what)
    await one.context.close()
  }
  const pc = { state: 'ready', version: { id: 'w1', name: '1.0.1', build: 9 }, everybody: { name: '1.0', build: 8 }, canHold: true }
  const windows = await look(browser, { testers: fresh, hub: { state: 'ready', version, windows: pc }, more }, 'releases/windows')
  must(await windows.tab.locator('.versus').getByText('1.0.1').isVisible() && await windows.tab.getByRole('button', { name: 'Release to everybody' }).count() === 1, 'Windows has the same button once it has its list')
  await finger(windows.tab)
  await windows.tab.evaluate(() => { window.no = true })
  await windows.tab.getByRole('button', { name: 'Release to everybody' }).click()
  await windows.tab.locator('.act .bad').waitFor()
  await windows.tab.getByRole('button', { name: 'Mac', exact: true }).click()
  must(!await windows.tab.locator('.act .bad').count(), 'what went wrong there doesn’t stand at the Mac')
  await windows.context.close()
  const first = { ...pc, everybody: null }
  for (const [windows, all, words, buttons, what] of [[first, 'None yet', 'Hold…', 1, 'the first version for Windows has the button, and nobody has one yet'], [{ ...first, state: 'nothing', version: null, canHold: false }, 'None yet', 'Nothing to release yet.', 0, 'no version for Windows yet'],
    [{ ...first, state: 'back', canHold: false, wasOut: true }, /^None$/, 'Taken back', 0, 'the first one taken back'], [{ state: 'unknown' }, 'Not known here yet', 'We can’t see the versions right now.', 0, 'when nobody knows, it doesn’t say none']]) {
    const one = await look(browser, { testers: fresh, hub: { state: 'ready', version, windows }, more }, 'releases/windows')
    must(await one.tab.locator('.act').getByText(words).first().isVisible() && await one.tab.locator('.versus').getByText(all).count() > 0 && await one.tab.getByRole('button', { name: 'Release to everybody' }).count() === buttons && !one.errors.length, what)
    await one.context.close()
  }
  const none = await look(browser, { testers: fresh }, 'releases/windows')
  must(await none.tab.getByText('Releasing from here doesn’t work yet.').isVisible() && !/Microsoft|Store/.test(await none.tab.locator('#main').innerText()), 'nothing sends Windows to a store')
  await none.context.close()
  for (const [role, set, to, make, line] of [['admin', {}, 'you', 0, 0], ['super', {}, 'you', 1, 0], ['super', more, 'you', 0, 1], ['super', { ...more, isReleaseSetUp: true }, 'you', 0, 0], ['super', { ...more, isReleaseSetUp: true }, 'you/release', 0, 1]]) {
    const you = await look(browser, { testers: fresh, role, more: set }, 'releases/mac')
    await you.tab.goto('https://admin.example.com/#/' + to)
    await you.tab.getByText('What happened').waitFor()
    must(await you.tab.getByRole('button', { name: 'Make one' }).count() === make && await you.tab.getByText('Line for the setup').count() === line, `${role} at ${to}: ${make ? 'can make the passkey' : line ? 'finds the line for the setup' : 'nothing to do there'}`)
    if (line) {
      await you.tab.evaluate(() => { Clipboard.prototype.writeText = async () => { throw new Error() } })
      await you.tab.getByRole('button', { name: 'Show', exact: true }).click()
      must(await you.tab.locator('dialog code').innerText() === 'https://admin.example.com AAAA', 'the line has the address and the key')
      await you.tab.getByRole('button', { name: 'Copy', exact: true }).click()
      must(await you.tab.getByText('Copying didn’t work. Select the line.').isVisible() && await you.tab.locator('dialog code').count() === 1, 'if copying fails it says so')
    }
    await you.context.close()
  }
}

for (const kind of [chromium, webkit]) {
  console.log(kind.name())
  const browser = await kind.launch({ executablePath: process.env[kind.name().toUpperCase()] })
  try {
    await oneClick(browser)
    await door(browser)
    await names(browser)
    await releasers(browser)
    await insights(browser)
    await isItGood(browser)
    // Until the setup ran there is nothing to press, and never another window.
    const off = await look(browser, { testers: fresh }, 'releases/mac')
    must(await off.tab.getByText('Releasing from here doesn’t work yet.').isVisible() && !await off.tab.locator('.act button').count(), 'without its settings the Mac has no button')
    await off.context.close()
    const home = await look(browser, { testers: old }, 'home')
    await home.tab.getByRole('link', { name: 'Mac testers don’t have 1.2.4' }).click()
    must(home.tab.url().endsWith('#/releases/mac') && home.context.pages().length === 1 && !home.asked.length, 'the Mac’s row on Home leads to Releases')
    await home.context.close()

    const pc = { state: 'ready', version: { id: 'w1', name: '1.2.3', build: 1 }, everybody: null, canHold: true }
    // Two rare things need the signer's own window on the Mac. Otherwise nothing leads there.
    const awake = { time: new Date().toISOString(), stopped: false }, asked = { name: '1.2.5', build: 3 }, ready = { state: 'ready', version, canHold: true }
    const why = { stop: 'No new version goes out. Only the Mac can allow it again.', below: 'New versions are stopped. Only the Mac can allow them again.', yes: '1.2.5 needs a yes on the Mac.', only: '1.2.5 changes how releases are made.' }
    for (const [about, path, words, link, what] of [
      [{ hub: ready, seen: { signer: { ...awake, asked } } }, 'mac', why.yes, 1, 'a build that needs a yes on the Mac says so below the button'],
      [{ hub: { state: 'nothing' }, seen: { signer: { ...awake, asked } } }, 'mac', why.only, 1, 'when nothing else waits it says more'],
      [{ hub: ready, seen: { signer: { ...awake, asked: { name: '1.2.4', build: 2 } } } }, 'mac', '', 0, 'an old question is over'],
      [{ hub: ready, seen: { signer: { ...awake, asked }, everybody: null } }, 'mac', '', 0, 'when a list is missing it says nothing'],
      [{ hub: { state: 'going', version }, seen: { signer: { ...awake, asked } } }, 'mac', '', 0, 'nor while a version goes out'],
      [{ hub: { state: 'stopped' } }, 'mac', why.stop, 1, 'a Stop says where it is lifted'],
      [{ hub: { state: 'out', version, canHold: false }, seen: { signer: { ...awake, stopped: true } } }, 'mac', why.stop, 1, 'also when the newest is out'],
      [{ hub: { state: 'out', version, canHold: true }, seen: { signer: { ...awake, stopped: true } } }, 'mac', why.below, 1, 'and below Take back when that is there'],
      [{ hub: { state: 'out', version, canHold: false }, seen: { signer: { ...awake, asked } } }, 'mac', why.only, 1, 'what is out makes room for a build that needs a yes'],
      [{ hub: { state: 'stopped' }, platform: 'iPhone' }, 'mac', why.stop, 0, 'a phone has the words and no link'],
      [{ hub: { state: 'stopped' }, role: 'admin' }, 'mac', '', 0, 'an admin has neither'],
      [{ hub: { ...ready, windows: pc }, seen: { signer: { ...awake, asked } } }, 'windows', '', 0, 'Windows doesn’t speak of the Mac’s build'],
    ]) {
      const one = await look(browser, { testers: fresh, more, ...about }, 'releases/' + path)
      const text = await one.tab.locator('.act').innerText(), to = one.tab.getByRole('button', { name: 'Open on this Mac' })
      must((words ? text.includes(words) : !/Mac/.test(text)) && await to.count() === link && !one.asked.length && !one.errors.length, what)
      if (link) {
        const coming = one.context.waitForEvent('page')
        await to.click()
        const popup = await coming
        await popup.waitForLoadState()
        must(JSON.stringify(one.asked) === JSON.stringify([['http://localhost:47201/?window', '', '', '']]) && await popup.evaluate(() => opener === null), 'the link opens exactly that window, and nothing goes along')
        must(await one.tab.locator('.act').getByText('Nothing opened? It only works on the Mac that signs.').count() === 1, 'and says what to do when none came')
      }
      await one.context.close()
    }

    // The notes belong to the version on that tab.
    const news = ['1.2.5', '1.2.4 (2)', '1.2.4', '1.2.3'].map(version => ({ version, groups: [{ name: 'New', points: ['In ' + version] }] }))
    const all = await look(browser, { testers: fresh, hub: { state: 'ready', version, windows: pc }, more, seen: { new: news, stores: { iphone: { version: '1.2.4 (2)', build: 9 }, android: null, runs: [] } } }, 'releases/windows')
    const shows = async words => must((await all.tab.locator('.news li').allInnerTexts()).join() === words, `the notes ${words ? 'of its own version' : 'stay out when nobody knows which ones'}`)
    await shows('In 1.2.3')
    for (const [name, words] of [['iPhone and iPad', 'In 1.2.4 (2)'], ['Android', ''], ['Mac', '']]) {
      await all.tab.getByRole('button', { name, exact: true }).click()
      await shows(words)
    }
    must(!all.errors.length, 'no errors ' + all.errors)
    await all.context.close()
  } finally {
    await browser.close()
  }
}
console.log('Good.')
