'use strict'
/* What the page "Insights" shows, and what "Server" says about the last 30 days. Loaded before admin.js, whose small parts it uses once it draws.
   Every number says what it means, where it is from and how old it is. What we don't know is said, and never drawn as 0. */
let numbers = null, asTable = false, asList = false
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
const seconds = ms => ms < 50 ? 'under 0.1 seconds' : (ms / 1000).toFixed(1) + ' seconds'
const answer = (question, words, note, more) => el('div', { class: 'answer' }, el('p', { class: 'small soft' }, question), el('h2', {}, words), note && el('p', { class: 'soft' }, note), more)

/* ---------- The server ---------- */

// We look every five minutes, so it isn't known to the minute.
const outage = ({ from, to, atLeast }) => to === null ? 'It goes on' : (atLeast ? 'At least ' : 'About ') + long(Math.max(5 * MINUTE, to - from)) + (atLeast ? ', then we couldn’t look' : '')
const sinceWhen = server => server.days[0].day <= server.today - 29 ? 'In the last 30 days' : 'Since ' + dayName(server.days[0].day)

function reach(server) {
  const question = 'Is the server up?'
  if (!server.at || !server.days.length) return el('section', { class: 'lead' }, answer(question, 'We don’t know yet', 'The first look is on its way.'))
  const isOld = Date.now() - server.at > GAP, { outages, now, before } = server
  const isFirstDay = Date.now() - server.since < 24 * 60 * MINUTE
  const words = isOld ? 'We can’t tell right now' : server.works ? isFirstDay ? 'Yes, right now' : `Yes, ${share(now)} of the time` : 'No, it doesn’t answer'
  const note = [isOld ? `The last look was ${when(server.at)}.` : !server.works && outages[0] && `Since ${when(outages[0].from)}.`,
    isFirstDay ? `We started looking ${when(server.since).split(',')[0]}.${outages.length ? ` ${many(outages.length, 'outage')} so far.` : ''}`
      : `${sinceWhen(server)}: ${outages.length ? many(outages.length, 'outage') : 'no outage'} in ${many(now.looks, 'look')}.`,
    before && `The 30 days before: ${share(before)}.`, server.unseen > 0 && `For ${long(server.unseen)} we couldn’t look, so we don’t know.`]
  const days = []
  for (let day = server.days[0].day; day <= server.today; day++) days.push(server.days.find(one => one.day === day) || { day })
  const says = one => `${dayName(one.day)}: ${!one.looks ? 'we couldn’t look' : one.good === one.looks ? 'every look got an answer' : `${one.looks - one.good} of ${one.looks} looks got no answer`}`
  return el('section', { class: 'lead' }, answer(question, words, note.filter(Boolean).join(' ')),
    days.length >= 7 && el('ul', { class: 'uptime', 'aria-label': 'Each day' }, ...days.map(one => el('li', { class: !one.looks ? 'unseen' : one.good < one.looks ? 'gap' : '', title: says(one) }, el('span', { class: 'unheard' }, says(one))))),
    days.length >= 7 && el('div', { class: 'ends small soft' }, el('span', {}, dayName(days[0].day)), el('span', {}, 'Today')),
    outages.length > 0 && el('div', { class: 'group' }, ...outages.slice(0, 5).map(one => row(When(one.from), outage(one)))))
}

function quick(server) {
  const days = server.days.filter(one => one.ms !== null), question = 'Is it quick?'
  if (!days.length) return el('section', { class: 'group tale' }, answer(question, 'We don’t know yet', ''))
  const last = days.at(-1), rest = days.slice(0, -1).map(one => one.ms).sort((a, b) => a - b), usual = rest[rest.length >> 1]
  const note = days.length < 7 ? 'Too early to compare: that needs a week.' : `Usually ${seconds(usual)}. ${last.ms > usual * 1.5 ? 'Slower than usual.' : last.ms < usual / 1.5 ? 'Quicker than usual.' : 'As before.'}`
  const choice = el('button', { type: 'button', class: 'link', 'aria-label': asList ? 'Show as picture' : 'Show as table' }, asList ? 'Picture' : 'Table')
  choice.onclick = () => { asList = !asList; again('.answer .link') }
  return el('section', { class: 'group tale' }, answer(question, `Answers in ${seconds(last.ms)} ${last.day === server.today ? 'today' : 'on ' + dayName(last.day)}`, note, days.length >= 7 && choice),
    days.length >= 7 && (asList ? el('div', { class: 'sheet', tabIndex: 0 }, el('table', { class: 'num' }, el('thead', {}, el('tr', {}, el('th', { scope: 'col' }, 'Day'), el('th', { scope: 'col' }, 'Answer time'))),
      el('tbody', {}, ...days.map(one => el('tr', {}, el('th', { scope: 'row' }, dayName(one.day)), el('td', {}, one.ms + ' ms'))).reverse()))) : line(days)))
}

function shape(name, about, words = '') {
  const one = document.createElementNS('http://www.w3.org/2000/svg', name)
  for (const [key, value] of Object.entries(about)) one.setAttribute(key, value)
  one.textContent = words
  return one
}
/** A line through the days. A day we didn't see is a hole in it. */
function line(days) {
  const all = el('div', { class: 'chart', tabIndex: 0, role: 'img', 'aria-label': `Answer time from ${days[0].ms} to ${days.at(-1).ms} milliseconds. Use the arrow keys, or show it as a table.` })
  const tip = el('div', { class: 'tip num', role: 'status', hidden: true })
  const [first, last] = [days[0].day, days.at(-1).day], high = 176, bottom = high - 28, top = 12, left = 48
  const most = Math.max(...days.map(one => one.ms)), step = [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000].find(one => one * 2 >= most) || most
  let wide = 0, at = days.length - 1
  const x = one => left + (one.day - first) / (last - first) * (wide - left - 8), y = ms => bottom - ms / (2 * step) * (bottom - top)
  const picture = shape('svg', { 'aria-hidden': 'true', height: high }), hair = shape('path', { class: 'hair' }), here = shape('circle', { r: 5 })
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
    picture.replaceChildren(...[0, step, 2 * step].flatMap(ms => [shape('path', { d: `M${left} ${y(ms)}H${wide}` }), shape('text', { x: 0, y: y(ms) + 4 }, ms)]),
      shape('text', { x: left, y: high - 4 }, dayName(first)), shape('text', { x: wide, y: high - 4, 'text-anchor': 'end' }, dayName(last)), shape('path', { class: 'is', d: way }), hair, here)
    rest()
  }).observe(all)
  return all
}

/* ---------- People and devices ---------- */
/* People online, new people and all people are exact, with their history. Each kind of device is exact only for today and the last 30 days:
   what is kept of it says "under 5" below five. Today isn't over, and a day that wasn't counted is not known, never 0. */
const UNDER = 'under 5', NOT = null
const THINGS = { people: 'People online', fresh: 'New people', all: 'All people' }, DEVICES = { iphone: 'iPhone and iPad', mac: 'Mac', windows: 'Windows', android: 'Android' }
let thing = 'people', by = 'day'
const say = count => count === NOT ? 'not known' : typeof count === 'number' ? count.toLocaleString('en') : count
/** A sum in which a night is missing is true as a least. */
const tell = one => (one.missing ? 'at least ' : '') + say(one.count)
const Tell = one => tell(one).replace(/^[aun]/, letter => letter.toUpperCase())
const Say = count => say(count).replace(/^[un]/, letter => letter.toUpperCase())

/** Every day that was or should have been counted, the oldest first. A night is about the day before it. */
function daysOf({ nights, today }) {
  if (!nights.length) return []
  const number = night => Date.parse(night.day) / 86400000, last = number(nights.at(-1))
  // The night's count is at about four. Some hours later without a new one, and a day is missing.
  const late = Math.max(0, Math.floor((Date.now() - (last * 24 + 7) * 60 * MINUTE) / (24 * 60 * MINUTE)))
  const all = Array.from({ length: last + late - number(nights[0]) + 1 }, (_, i) => ({ day: number(nights[0]) + i - 1 }))
  for (const night of nights) all[number(night) - number(nights[0])].night = night
  return all
}
/** What the chart shows of one thing: [{ day, count, isToday }]. */
function historyOf(use) {
  const days = daysOf(use), isKind = Object.hasOwn(DEVICES, thing), { today } = use
  // The first night has nothing to compare with, so new people begin with the second.
  const sum = at => {
    const all = days.slice(Math.max(1, at - 29), at + 1).map(one => one.night?.new ?? NOT), known = all.filter(one => one !== NOT)
    return known.length ? { count: known.reduce((a, b) => a + b, 0), missing: all.length - known.length } : { count: NOT }
  }
  const count = ({ night }) => !night ? NOT : isKind ? night.kinds[thing] : thing === 'all' ? night.accounts : thing === 'fresh' ? night.new : by === 'day' ? night.people : night.people30
  const all = days.map((one, at) => ({ day: one.day, ...(thing === 'fresh' && by === 'month' ? sum(at) : { count: count(one) }) }))
  if (thing === 'fresh') all.shift()
  // 30 whole days end with the last night, and what is kept of a kind too.
  if (today && !isKind && (by === 'day' || thing === 'all')) all.push({ day: days.length ? days.at(-1).day + 1 : 0, count: thing === 'all' ? today.accounts : thing === 'fresh' ? today.new : today.people, isToday: true })
  return all.slice(-30)
}
function change(all) {
  const now = all.at(-1), before = all.at(-2)
  if (!now || now.count === NOT) return ''
  // Before the first count of a day the number is of the day before, and says so.
  const isLast = by === 'day' && !now.isToday, gap = before && before.count !== NOT && now.count - before.count, than = now.isToday ? 'yesterday' : 'the day before'
  if (now.missing) return many(now.missing, 'day') + ' not known'
  if (isLast) return dayName(now.day)
  if (!before) return 'The first day'
  if (before.missing) return 'The day before: ' + tell(before)
  return before.count === NOT ? `${now.isToday ? 'Yesterday' : 'The day before'}: not known` : gap > 0 ? `${gap.toLocaleString('en')} more than ${than}` : gap ? `${now.isToday ? 'Yesterday' : 'The day before'}: ${say(before.count)}` : `As many as ${than}`
}
/** Draws again, and the keyboard stays where it was. */
function again(where) {
  drawn = ''
  draw()
  main.querySelector(where)?.focus({ preventScroll: true })
}
const withThing = (id, work) => { const was = thing; thing = id; const is = work(); thing = was; return is }

function whoUses(use) {
  const isKind = Object.hasOwn(DEVICES, thing), all = historyOf(use), name = THINGS[thing] || DEVICES[thing]
  const choice = el('div', { class: 'choice', role: 'group', 'aria-label': 'Show' }, ...[['day', 'Today'], ['month', '30 days']].map(([id, words]) => {
    const one = el('button', { type: 'button', 'data-by': id, 'aria-pressed': by === id }, words)
    one.onclick = () => { by = id; again(`[data-by=${id}]`) }
    return one
  }))
  const pressing = (id, ...inside) => {
    const one = el('button', { type: 'button', 'data-is': id, 'aria-pressed': thing === id }, ...inside)
    one.onclick = () => { thing = id; again(`[data-is=${id}]`) }
    return one
  }
  const figures = el('div', { class: 'figures' }, ...Object.entries(THINGS).map(([id, words]) => withThing(id, () => {
    const days = historyOf(use), last = days.at(-1) || { count: NOT }
    return [id, el('span', {}, words), el('strong', { class: last.count === NOT ? 'not' : last.missing ? 'least' : '' }, Tell(last)), el('span', {}, change(days))]
  })).map(parts => pressing(...parts)))
  const kinds = by === 'month' ? use.night?.kinds30 : (use.today || use.night)?.kinds, most = Math.max(1, ...Object.values(kinds || {}))
  const title = name + (thing === 'all' ? '' : by === 'day' || isKind ? ', each day' : ', in 30 days')
  const swap = button(asTable ? 'Chart' : 'Table', () => { asTable = !asTable; again('.plot .link') })
  const key = (look, words) => el('span', {}, el('i', { class: look, 'aria-hidden': 'true' }), words), has = count => all.some(one => one.count === count), hasToday = thing !== 'all' && all.at(-1)?.isToday, hasLeast = all.some(one => one.missing)
  return [el('div', { class: 'label uses' }, el('h2', {}, 'People and devices'), choice), figures,
    el('section', { class: 'group plot' }, el('div', { class: 'above' }, el('h2', {}, title), all.length > 1 && swap),
      all.length < 2 ? el('div', { class: 'empty' }, el('b', {}, `${name}: ${say(all[0]?.count ?? NOT)}`), el('p', {}, 'Tomorrow you can compare.'))
        : asTable ? el('div', { class: 'sheet', tabIndex: 0 }, el('table', { class: 'num' }, el('thead', {}, el('tr', {}, el('th', { scope: 'col' }, 'Day'), el('th', { scope: 'col' }, name))),
          el('tbody', {}, ...all.map(one => el('tr', {}, el('th', { scope: 'row' }, one.isToday ? 'Today so far' : dayName(one.day)), el('td', {}, Tell(one)))).reverse()))) : bars(all, name),
      all.length > 1 && !asTable && (hasToday || hasLeast || has(UNDER) || has(NOT)) && el('p', { class: 'small soft marks' }, has(UNDER) && key('', 'Under 5. We don’t keep it closer, so nobody can be recognised.'), hasToday && key('', 'Today so far'), hasLeast && key('', 'At least. A day in it isn’t known.'), has(NOT) && key('no', 'Not known'))),
    el('ul', { class: 'group kinds' }, ...Object.entries(DEVICES).map(([id, words]) => {
      const count = kinds ? kinds[id] : NOT, bar = el('i', { 'aria-hidden': 'true' })
      bar.style.setProperty('--part', (count || 0) / most * 100 + '%')
      return el('li', {}, pressing(id, picture(id), el('strong', { class: count === NOT ? 'not' : '' }, Say(count)), el('span', { class: 'soft' }, words), bar))
    }))]
}

/** Each day or week is a count of its own, so bars and no line. Today isn't over, "under 5" isn't a number and "at least" isn't all, so they are only an outline. Not known is a dash. */
function bars(all, name, { telling, from = '', unit = '' } = {}) {
  const counts = all.map(one => one.count), tip = el('div', { class: 'tip num', role: 'status', hidden: true }), last = all.length - 1
  const box = el('div', { class: 'curve', tabIndex: 0, role: 'img', 'aria-label': `${name}: from ${(telling || tell)(all[0])} to ${(telling || tell)(all[last])}. Use the arrow keys, or press Table.` })
  const high = 216, top = 12, bottom = high - 28, most = Math.max(5, ...counts.filter(Number)), left = Math.max(36, (most.toLocaleString('en') + unit).length * 8 + 12)
  const step = [1, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 2500, 5000, 10000, 25000, 100000, 1000000].find(one => one * 4 >= most) || most, rows = Math.max(2, Math.ceil(most / step))
  const svg = shape('svg', { 'aria-hidden': 'true', height: high })
  let wide = 0, at = last, marks = []
  const slot = () => (wide - left) / all.length, x = i => left + slot() * (i + .5), y = count => bottom - count / (rows * step) * (bottom - top)
  const show = i => {
    at = i
    tip.hidden = false
    tip.replaceChildren(el('b', {}, (telling || Tell)(all[i])), all[i].isToday ? 'Today so far' : from + dayName(all[i].day))
    tip.style.left = Math.max(0, Math.min(wide - tip.offsetWidth, x(i) - tip.offsetWidth / 2)) + 'px'
    marks.forEach((one, other) => { one.style.opacity = other === i ? 1 : .45 })
  }
  const rest = () => { tip.hidden = true; at = last; marks.forEach(one => { one.style.opacity = 1 }) }
  const mark = (count, i) => {
    const w = Math.min(40, slot() - (slot() > 20 ? 8 : slot() > 12 ? 4 : 2)), l = x(i) - w / 2
    if (count === NOT) return shape('path', { class: 'gone', d: `M${x(i) - Math.min(6, w / 2)} ${bottom - 10}h${Math.min(12, w)}` })
    if (count === 0) return shape('path', { class: 'one', d: `M${l} ${bottom}h${w}v-2h${-w}z` })
    const h = bottom - y(count === UNDER ? 5 : count), r = Math.min(4, h, w / 2)
    return shape('path', { class: count === UNDER || all[i].missing || all[i].isToday && thing !== 'all' ? 'far' : 'one', d: `M${l} ${bottom}v${-(h - r)}q0 ${-r} ${r} ${-r}h${w - 2 * r}q${r} 0 ${r} ${r}v${h - r}z` })
  }
  box.append(svg, tip)
  box.onpointermove = event => show(Math.max(0, Math.min(last, Math.floor((event.clientX - box.getBoundingClientRect().left - left) / slot()))))
  box.onpointerleave = box.onblur = rest
  box.onkeydown = event => {
    const go = { ArrowLeft: -1, ArrowRight: 1 }[event.key]
    if (!go) return
    event.preventDefault()
    show(tip.hidden ? at : Math.max(0, Math.min(last, at + go)))
  }
  new ResizeObserver(() => {
    if (!box.clientWidth || wide === box.clientWidth) return
    wide = box.clientWidth
    svg.setAttribute('width', wide)
    marks = counts.map(mark)
    const words = [[x(0) - slot() / 2, dayName(all[0].day), 'start'], ...(last > 3 ? [[x(last >> 1), dayName(all[last >> 1].day), 'middle']] : []), [wide, all[last].isToday ? 'Today' : dayName(all[last].day), 'end']]
    svg.replaceChildren(...Array.from({ length: rows + 1 }, (_, i) => [shape('path', { class: 'grid', d: `M${left} ${y(i * step)}H${wide}` }), shape('text', { x: 0, y: y(i * step) + 4 }, (i * step).toLocaleString('en') + (i ? unit : ''))]).flat(),
      ...marks, ...words.map(([from, text, anchor]) => shape('text', { x: from, y: high - 4, 'text-anchor': anchor }, text)))
    rest()
  }).observe(box)
  return box
}

/* Once a week, and only for groups of five people or more. Close to nobody or everybody it is a word and no number: the count itself is made like that. */
const STAY = [['Has a computer and a second device', 'week', 'two'], ['Online a week later', 'week', 'online'], ['Online a month later', 'month', 'online']]
function stays(newest) {
  return [el('div', { class: 'label uses' }, el('h2', {}, 'Do new people stay?')), el('div', { class: 'stays' }, ...STAY.map(([name, when, what]) => {
    const group = newest[when], isWeek = when === 'week', got = group?.[what]
    // Too few people in one week, and up to four are counted together.
    const joined = 'joined ' + (!group || group.weeks === 1 ? isWeek ? 'a week ago' : 'a month ago' : isWeek ? `1 to ${group.weeks + 1} weeks ago` : '1 to 2 months ago')
    const card = (big, note, more) => el('section', { class: 'group stay' }, el('h2', {}, name), el('div', {}, el('strong', {}, big), el('span', { class: 'soft' }, note)), more)
    if (!group) return card('Too few people', `It needs at least 5 who ${joined}.`)
    if (typeof got !== 'number') return card(got.replace(/^./, letter => letter.toUpperCase()), `of ${group.people.toLocaleString('en')} who ${joined}`)
    const bar = el('div', { class: 'part', 'aria-hidden': 'true' }, el('i'))
    bar.style.setProperty('--part', got / group.people * 100 + '%')
    return card(`${got.toLocaleString('en')} of ${group.people.toLocaleString('en')}`, 'who ' + joined, bar)
  }))]
}

/** The page is a row of parts, one below the other. */
function drawInsights() {
  const only = (...about) => [el('div', { class: 'middle' }, hero(...about))]
  if (!numbers) return silence ? only('No answer', silence, button('Try again', show, 'main')) : only('One moment', 'We’re looking.')
  const { use } = numbers
  if (!use) return only('Nothing counted yet', 'How many people use Tiptop isn’t counted yet.')
  if (!use.nights.length && !use.today) return only('No answer', 'The server doesn’t tell us its numbers right now.', button('Try again', show, 'main'))
  return [el('div', { class: 'head' }, el('div', {}, el('h1', { tabIndex: -1 }, 'Insights'), el('p', {}, use.nights.length ? 'People with an account, you and your testers too.' : 'Counting began today.'))),
    ...whoUses(use),
    ...(numbers.good ? good(numbers.good) : []),
    ...(use.week ? stays(use.week) : []),
    use.week && el('p', { class: 'soft small count' }, `New people are counted once a week, last on ${dayName(Date.parse(use.week.day) / 86400000)}, without people who deleted their account. Online means a device was on, not that somebody used it.`)].filter(Boolean)
}
/** The line at the very bottom. */
function lookedInsights() {
  const at = numbers?.use && (numbers.use.today || numbers.use.night)?.at
  return [at && `Counted ${when(at * 1000)}. About four times a day.`, silence].filter(Boolean).join(' ')
}
