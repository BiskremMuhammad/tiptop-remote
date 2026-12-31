'use strict'
/* What the page "Insights" shows. Loaded before admin.js, whose small parts it uses once it draws.
   Every number says what it means, where it is from and how old it is. What we don't know is said, and never drawn as 0. */
let numbers = null, asTable = false
const askInsights = async () => { numbers = await ask('insights?east=' + -new Date().getTimezoneOffset()) }

const MINUTE = 60000
// Longer without a look, and we don't know how it is now.
const GAP = 12 * MINUTE
const dayName = number => new Date(number * 86400000).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', timeZone: 'UTC' })
const many = (count, one, more = one + 's') => `${count.toLocaleString('en')} ${count === 1 ? one : more}`
function long(ms) {
  const minutes = Math.max(1, Math.round(ms / MINUTE)), hours = Math.floor(minutes / 60)
  return minutes < 60 ? minutes + ' min' : hours < 48 ? `${hours} h${minutes % 60 ? ` ${minutes % 60} min` : ''}` : many(Math.round(hours / 24), 'day')
}
/** Never 100 when there was an outage. */
const share = ({ good, looks }) => good === looks ? '100 %' : (Math.min(99.9, Math.floor(good / looks * 1000) / 10)) + ' %'
const seconds = ms => ms < 1000 ? many(ms, 'millisecond') : (ms / 1000).toFixed(1) + ' seconds'
const answer = (question, words, note, more) => el('div', { class: 'answer' }, el('p', { class: 'small soft' }, question), el('h2', {}, words), note && el('p', { class: 'soft' }, note), more)

/* ---------- The server ---------- */

// We look every five minutes, so it isn't known to the minute.
const outage = ({ from, to, atLeast }) => to === null ? 'It goes on' : (atLeast ? 'At least ' : 'About ') + long(Math.max(5 * MINUTE, to - from)) + (atLeast ? ', then we couldn’t look' : '')
const sinceWhen = server => server.days[0].day <= server.today - 29 ? 'In the last 30 days' : 'Since ' + dayName(server.days[0].day)

function reach(server) {
  const question = 'Can people reach their computers?'
  if (!server.at || !server.days.length) return el('section', { class: 'lead' }, answer(question, 'We don’t know yet', 'The first look is on its way.'))
  const isOld = Date.now() - server.at > GAP, { outages, now, before } = server
  const words = isOld ? 'We can’t tell right now' : server.works ? now.looks < 288 && !outages.length ? 'Yes, at every look so far' : `Yes, ${share(now)} of the time` : 'No, the server doesn’t answer'
  const note = [isOld ? `The last look was ${when(server.at)}.` : !server.works && outages[0] && `Since ${when(outages[0].from)}.`,
    `${sinceWhen(server)}: ${outages.length ? many(outages.length, 'outage') : 'no outage'} in ${many(now.looks, 'look')}.`,
    before && `The 30 days before: ${share(before)}.`, server.unseen > 0 && `For ${long(server.unseen)} we couldn’t look, so we don’t know.`]
  const days = []
  for (let day = server.days[0].day; day <= server.today; day++) days.push(server.days.find(one => one.day === day) || { day })
  const says = one => `${dayName(one.day)}: ${!one.looks ? 'we couldn’t look' : one.good === one.looks ? 'every look got an answer' : `${one.looks - one.good} of ${one.looks} looks got no answer`}`
  return el('section', { class: 'lead' }, answer(question, words, note.filter(Boolean).join(' ')),
    el('ul', { class: 'uptime', 'aria-label': 'Each day' }, ...days.map(one => el('li', { class: !one.looks ? 'unseen' : one.good < one.looks ? 'gap' : '', title: says(one) }, el('span', { class: 'unheard' }, says(one))))),
    days.length > 1 && el('div', { class: 'ends small soft' }, el('span', {}, dayName(days[0].day)), el('span', {}, 'Today')),
    outages.length > 0 && el('div', { class: 'group' }, ...outages.slice(0, 5).map(one => row(When(one.from), outage(one)))))
}

function quick(server) {
  const days = server.days.filter(one => one.ms !== null), question = 'Is it quick?'
  if (!days.length) return el('section', { class: 'group tale' }, answer(question, 'We don’t know yet', ''))
  const last = days.at(-1), rest = days.slice(0, -1).map(one => one.ms).sort((a, b) => a - b), usual = rest[rest.length >> 1]
  const note = rest.length < 7 ? 'Too early to compare: that needs a week.' : `Usually ${seconds(usual)}. ${last.ms > usual * 1.5 ? 'Slower than usual.' : last.ms < usual / 1.5 ? 'Quicker than usual.' : 'As before.'}`
  const choice = el('button', { type: 'button', class: 'link', 'aria-label': asTable ? 'Show as picture' : 'Show as table' }, asTable ? 'Picture' : 'Table')
  choice.onclick = () => { asTable = !asTable; drawn = ''; draw(); main.querySelector('.answer .link')?.focus() }
  return el('section', { class: 'group tale' }, answer(question, `Answers in ${seconds(last.ms)} ${last.day === server.today ? 'today' : 'on ' + dayName(last.day)}`, note, days.length > 2 && choice),
    days.length > 2 && (asTable ? el('div', { class: 'sheet', tabIndex: 0 }, el('table', { class: 'num' }, el('thead', {}, el('tr', {}, el('th', { scope: 'col' }, 'Day'), el('th', { scope: 'col' }, 'Answer time'))),
      el('tbody', {}, ...days.map(one => el('tr', {}, el('th', { scope: 'row' }, dayName(one.day)), el('td', {}, one.ms + ' ms'))).reverse()))) : line(days)))
}

/** A line through the days. A day we didn't see is a hole in it. */
function line(days) {
  const all = el('div', { class: 'chart', tabIndex: 0, role: 'img', 'aria-label': `Answer time from ${days[0].ms} to ${days.at(-1).ms} milliseconds. Use the arrow keys, or show it as a table.` })
  const tip = el('div', { class: 'tip num', role: 'status', hidden: true })
  const make = (name, about, words = '') => {
    const one = document.createElementNS('http://www.w3.org/2000/svg', name)
    for (const [key, value] of Object.entries(about)) one.setAttribute(key, value)
    one.textContent = words
    return one
  }
  const [first, last] = [days[0].day, days.at(-1).day], high = 176, bottom = high - 28, top = 12, left = 48
  const most = Math.max(...days.map(one => one.ms)), step = [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000].find(one => one * 2 >= most) || most
  let wide = 0, at = days.length - 1
  const x = one => left + (one.day - first) / (last - first) * (wide - left - 8), y = ms => bottom - ms / (2 * step) * (bottom - top)
  const picture = make('svg', { 'aria-hidden': 'true', height: high }), hair = make('path', { class: 'hair' }), here = make('circle', { r: 5 })
  const show = index => {
    at = index
    const one = days[at]
    tip.hidden = false
    tip.replaceChildren(el('b', {}, one.ms + ' ms'), dayName(one.day))
    tip.style.left = Math.max(0, Math.min(wide - tip.offsetWidth, x(one) - tip.offsetWidth / 2)) + 'px'
    hair.setAttribute('d', `M${x(one)} ${top}V${bottom}`)
    here.setAttribute('cx', x(one))
    here.setAttribute('cy', y(one.ms))
  }
  const rest = () => { show(days.length - 1); tip.hidden = true; hair.removeAttribute('d') }
  all.append(picture, tip)
  all.onpointermove = event => {
    const from = event.clientX - all.getBoundingClientRect().left
    show(days.reduce((best, one, i) => Math.abs(x(one) - from) < Math.abs(x(days[best]) - from) ? i : best, 0))
  }
  all.onpointerleave = all.onblur = rest
  all.onkeydown = event => {
    const go = { ArrowLeft: -1, ArrowRight: 1 }[event.key]
    if (!go) return
    event.preventDefault()
    show(tip.hidden ? at : Math.max(0, Math.min(days.length - 1, at + go)))
  }
  new ResizeObserver(() => {
    if (!all.clientWidth || wide === all.clientWidth) return
    wide = all.clientWidth
    picture.setAttribute('width', wide)
    const way = days.map((one, i) => `${i && days[i - 1].day === one.day - 1 ? 'L' : 'M'}${x(one)} ${y(one.ms)}h0`).join('')
    picture.replaceChildren(...[0, step, 2 * step].flatMap(ms => [make('path', { d: `M${left} ${y(ms)}H${wide}` }), make('text', { x: 0, y: y(ms) + 4 }, ms)]),
      make('text', { x: left, y: high - 4 }, dayName(first)), make('text', { x: wide, y: high - 4, 'text-anchor': 'end' }, dayName(last)), make('path', { class: 'is', d: way }), hair, here)
    rest()
  }).observe(all)
  return all
}

/* ---------- What GitHub says ---------- */

const noGithub = github => github.isSilent ? 'GitHub doesn’t answer. We try again every hour.' : 'We’re asking GitHub.'

function shipping(github) {
  const question = 'How long does a version take to the testers?', { ships } = github
  if (!ships.length) return el('section', { class: 'group tale' }, answer(question, 'We don’t know yet', noGithub(github)))
  const took = (ship, at) => new Date(at) - new Date(ship.start)
  // The Mac waits for a person, so it isn't in the sentence.
  const slowest = ship => ship.iphone.at && ship.android.at ? Math.max(took(ship, ship.iphone.at), took(ship, ship.android.at)) : null
  const [now, ...older] = ships, before = older.find(one => slowest(one) !== null)
  const words = !now.built ? `${plain(now.version)} couldn’t be built` : slowest(now) !== null ? `${long(slowest(now))} to iPhone and Android`
    : [now.iphone, now.android].some(way => way.how === 'failed') ? `${plain(now.version)} didn’t reach every store` : `${plain(now.version)} goes by hand`
  const store = (ship, way) => way.at ? long(took(ship, way.at)) : way.how === 'failed' ? el('span', { class: 'bad' }, 'Failed') : 'By hand'
  const mac = (ship, i) => ship.mac ? long(took(ship, ship.mac)) : !ship.built ? el('span', { class: 'bad' }, 'Failed') : !github.at ? 'No answer' : i ? 'Not sent' : 'Not yet'
  return el('section', { class: 'group tale' }, answer(question, words, (before ? `Build ${before.build} took ${long(slowest(before))}. ` : '') + 'From the merge until it was sent to the store. On the Mac it also waits for a yes.'),
    el('table', { class: 'num' }, el('thead', {}, el('tr', {}, el('td', {}), ...['iPhone', 'Android', 'Mac'].map(name => el('th', { scope: 'col' }, name)))),
      el('tbody', {}, ...ships.map((ship, i) => el('tr', {}, el('th', { scope: 'row' }, plain(ship.version), el('small', {}, 'Build ' + ship.build)), el('td', {}, store(ship, ship.iphone)), el('td', {}, store(ship, ship.android)), el('td', {}, mac(ship, i)))))),
    el('p', { class: 'small soft' }, 'Windows goes by hand, so there is no time for it.'))
}

function downloads(github) {
  const question = 'How often is the Mac app loaded?', all = github.downloads.map(one => ({ ...one, loaded: one.dmg + one.zip }))
  if (!all.length) return el('section', { class: 'group tale' }, answer(question, 'We don’t know yet', noGithub(github)))
  const most = all.reduce((best, one) => one.loaded > best.loaded ? one : best)
  const more = most.before === null ? '' : most.loaded > most.before ? `${most.loaded - most.before} more than a week ago. ` : 'None in the last week. '
  return el('section', { class: 'group tale' }, answer(question, most.loaded ? `${most.version} was loaded ${most.loaded === 1 ? 'once' : most.loaded.toLocaleString('en') + ' times'}` : 'Nobody has loaded it yet', more + 'These are downloads, not people. Our own tests and robots count too.'),
    el('ul', { class: 'bars num' }, ...all.map(one => {
      const bar = el('i')
      bar.style.width = one.loaded / (most.loaded || 1) * 80 + '%'
      return el('li', {}, one.version, el('span', { class: 'soft' }, `, build ${one.build}` + (one.loaded ? ': ' + [one.dmg && one.dmg + ' new', one.zip && one.zip + ' as an update'].filter(Boolean).join(', ') : '')), el('span', { class: 'bar' }, one.loaded > 0 && bar, el('b', {}, one.loaded)))
    })))
}

function drawInsights() {
  if (!numbers) return [el('div', { class: 'middle' }, silence ? hero('No answer', silence, button('Try again', show, 'main')) : hero('One moment', 'We’re looking.'))]
  const { server, github } = numbers
  const from = [server.at && `Our own look every five minutes, last ${when(server.at)}, from the machine the server is on.`, github.at && `GitHub’s numbers are from ${when(github.at)}${github.isSilent ? ', now it doesn’t answer' : ''}.`, silence]
  return [el('div', { class: 'head' }, el('div', {}, el('h1', { tabIndex: -1 }, 'Insights'), el('p', {}, from.filter(Boolean).join(' ')))), reach(server),
    el('div', { class: 'two even' }, el('div', { class: 'stack' }, shipping(github), quick(server)), downloads(github)),
    el('div', { class: 'later' }, part('What we can’t say yet', null, row('How many accounts are online', 'Nothing counts them yet'), row('Who has the newest version', 'Our server doesn’t count versions'), row('Stars and reviews', 'When the apps are in the stores')))]
}
