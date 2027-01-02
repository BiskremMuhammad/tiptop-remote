'use strict'
/* "Is it good?" on the page "Insights": one report a week from each device whose owner said yes, only as sums, about eight days after the week ended.
   It speaks of devices and never of people. Below 100 openings nothing is judged, and the real numbers stand there. By kind of device there is only how many opened a computer and how often that worked. */

const FAILED = { noAnswer: 'The computer didn’t answer', line: 'No way through the network', notAllowed: 'Not allowed there', noPicture: 'No picture came', pin: 'PIN or fingerprint', version: 'Another version of Tiptop', other: 'Something else', unsaid: 'Not known' }
const KINDS_THERE = { ios: 'iPhone and iPad', mac: 'Mac', windows: 'Windows', android: 'Android', others: 'Others' }
const USES = { clipboard: 'Clipboard', files: 'Files', secondDisplay: 'Second display', keyMapping: 'Key mapping', dictation: 'Dictation', zoom: 'Zoom' }
const STAMPS = { good: ['M5 12.5l4.5 4.5L19 7.5', 'Good'], bad: ['M12 6v8M12 18v.1', 'Not good yet'], early: ['M12 4v8.5l5.5 3.5', 'Too early to say'] }
// Each is [minutes, openings that worked, days with one] of a week.
const SPANS = {
  session: ['Average session', ([all, times]) => times ? Math.round(all / times) : NOT, asTime, ''],
  day: ['Average time a day', ([all, , days]) => days ? Math.round(all / days) : NOT, asTime, 'on a day they used it'],
  total: ['Total time', ([all]) => Math.round(all / 60), count => many(count, 'hour'), 'of those who share'],
}
/** All goals, each as [this many, of so many]. The words on the page come from here too. */
const GOALS = { worked: [97, 100], quick: [3, 4], lost: [3, 100], sharp: [85, 100], often: [1, 2] }
/** Below so many openings nothing is judged. And a reason counts only when so many devices had it. */
const ENOUGH = 100, COMMON = 5
const reaches = (part, all, [some, of]) => part * of >= all * some
let span = 'session', asWeeks = false

const sum = all => all.reduce((a, b) => a + b, 0)
function asTime(all) { return all < 60 ? `${all} min` : `${Math.floor(all / 60)} h${all % 60 ? ` ${all % 60} min` : ''}` }
/** From 100 on "97 of 100", below that the real numbers. Never rounded up, so that a missed goal doesn't look reached. */
const outOf = (part, all) => all >= 100 ? `${Math.floor(part * 100 / all)} of 100` : `${part} of ${all}`
/** The same for what shouldn't happen: "over 3 of 100" when it would only be rounded down to the goal. */
function lostOf(part, all) {
  const [most] = GOALS.lost, near = Math.round(part * 100 / all)
  return all < 100 ? `${part} of ${all}` : near === 0 && part ? 'under 1 of 100' : near === most && part * 100 > all * most ? `over ${most} of 100` : `${near} of 100`
}

const stamp = (is, size = '') => el('span', { class: `stamp ${is} ${size}`, role: 'img', 'aria-label': STAMPS[is][1] }, drawing(24, STAMPS[is][0], ''))
function meter(part, goal) {
  const one = el('div', { class: 'meter', 'aria-hidden': 'true' }, el('i'), el('b'))
  one.style.setProperty('--part', part * 100 + '%')
  one.style.setProperty('--goal', goal[0] / goal[1] * 100 + '%')
  return one
}
/** $rows: [name, how long its bar is, words]. */
const rank = (title, rows, most, kind = '') => el('div', { class: 'rank ' + kind }, el('h3', {}, title), el('ul', {}, ...rows.map(([name, count, words]) => {
  const bar = el('i', { 'aria-hidden': 'true' })
  bar.style.setProperty('--part', count / (most || 1) * 100 + '%')
  return el('li', {}, el('span', {}, name), bar, el('b', {}, words ?? count.toLocaleString('en')))
})))
const facts = (...all) => el('dl', { class: 'facts' }, ...all.map(([name, value]) => el('div', {}, el('dt', {}, name), el('dd', {}, value))))
const question = (is, words, kind, goal, ...inside) => el('section', { class: 'group asks ' + kind }, el('div', { class: 'above' }, el('h2', {}, words), is && stamp(is)), ...inside, goal && el('p', { class: 'small soft goal' }, goal))
const large = (words, note) => el('div', { class: 'large' }, el('strong', {}, words), el('span', { class: 'soft' }, note))
const alone = (is, title, words) => el('section', { class: 'group asks lone' }, stamp(is, 'mid'), el('div', {}, el('h2', {}, title), el('p', { class: 'soft' }, words)))

/** Monday to Sunday, as "4 to 10 January". */
function weekOf(day) {
  const at = new Date(Date.parse(day)), end = new Date(+at + 6 * 86400000), long = { day: 'numeric', month: 'long', timeZone: 'UTC' }
  return `${at.getUTCMonth() === end.getUTCMonth() ? at.getUTCDate() : at.toLocaleDateString('en-GB', long)} to ${end.toLocaleDateString('en-GB', long)}`
}

/** Three numbers of the time of those who share. Each is a button for the chart below it. */
function times(weeks) {
  const lineOf = id => weeks.map(({ day, time }) => ({ day: Date.parse(day) / 86400000, count: time ? SPANS[id][1](time) : NOT }))
  const tellIn = id => one => one.count === NOT ? 'Not known' : SPANS[id][2](one.count)
  const since = (id, [now, before]) => {
    if (!before) return 'The first week'
    if (now.count === NOT) return ''
    const gap = now.count - before.count
    return before.count === NOT ? 'Week before: not known' : gap ? `${SPANS[id][2](Math.abs(gap))} ${gap > 0 ? 'more' : 'less'} than the week before` : 'As the week before'
  }
  const all = lineOf(span), name = SPANS[span][0], telling = tellIn(span)
  const swap = button(asWeeks ? 'Chart' : 'Table', () => { asWeeks = !asWeeks; again('.times .above .link') })
  return el('div', { class: 'times' },
    el('div', { class: 'figures' }, ...Object.entries(SPANS).map(([id, [words, , , more]]) => {
      const line = lineOf(id), last = line.at(-1)
      const one = el('button', { type: 'button', 'data-span': id, 'aria-pressed': span === id }, el('span', {}, words), el('strong', { class: last.count === NOT ? 'not' : '' }, tellIn(id)(last)), more && el('span', {}, more), el('span', {}, since(id, line.slice(-2).reverse())))
      one.onclick = () => { span = id; again(`[data-span=${id}]`) }
      return one
    })),
    ...(all.length < 2 ? [] : [el('div', { class: 'above' }, el('h3', {}, name + ', each week'), swap),
      asWeeks ? el('div', { class: 'sheet', tabIndex: 0 }, el('table', { class: 'num' }, el('thead', {}, el('tr', {}, el('th', { scope: 'col' }, 'Week from'), el('th', { scope: 'col' }, name))),
        el('tbody', {}, ...all.map(one => el('tr', {}, el('th', { scope: 'row' }, dayName(one.day)), el('td', {}, telling(one)))).reverse())))
        : bars(all, name, { telling, from: 'Week from ', unit: span === 'total' ? ' h' : ' min' }),
      !asWeeks && all.some(one => one.count === NOT) && el('p', { class: 'small soft marks' }, el('span', {}, el('i', { class: 'no', 'aria-hidden': 'true' }), 'Not known'))]))
}

/** Only what is sure: in "Others" there may be phones and computers. */
function fromWhat({ groups, notes }) {
  const of = kind => groups.find(one => one.kind === kind)?.notes || 0, phones = of('ios') + of('android')
  const least = of('mac') && of('windows') ? phones + of('others') : phones, most = of('ios') && of('android') ? phones : phones + of('others')
  if (!groups.length) return ''
  return least * 2 > notes ? 'Mostly from a phone or tablet' : most * 2 < notes ? 'Mostly from a computer' : least === most ? 'From phones and computers alike' : ''
}

/** What comes first: it must open, then quickly, then hold, then look good, then be used. A reason or lost connections count only from 5 devices on. */
function judged(last) {
  const { opened, worked, lost, picture, rougher, days, notes } = last, unsaid = opened - worked - sum(Object.values(last.failed).map(([count]) => count))
  const why = Object.entries({ ...last.failed, unsaid: [Math.max(0, unsaid), 0] }).filter(([, [count]]) => count).sort((a, b) => b[1][0] - a[1][0])
  const told = sum(picture), quick = picture[0] + picture[1], saw = sum(rougher), always = rougher[0], often = days[2] + days[3], enough = opened >= ENOUGH
  const per = count => !enough ? count.toLocaleString('en') : count * 200 < opened ? 'under 1' : String(Math.round(count * 100 / opened))
  const fails = !reaches(worked, opened, GOALS.worked), late = !reaches(quick, told, GOALS.quick), isOver = lost[0] * GOALS.lost[1] > worked * GOALS.lost[0], drops = isOver && lost[1] >= COMMON, blurs = !reaches(always, saw, GOALS.sharp), rare = !reaches(often, notes, GOALS.often)
  const common = why.find(([, [, devices]]) => devices >= COMMON)
  const first = !enough ? ['early', 'Is anything urgent?', 'Too early to say', `It needs at least ${ENOUGH} openings in the week.`] : [
    fails && (common ? [FAILED[common[0]], `${per(common[1][0])} of 100 openings fail because of it, on ${common[1][1]} devices.`] : ['Openings fail', `${per(opened - worked)} of 100. No reason is common to ${COMMON} devices.`]),
    late && ['The picture comes late', `On ${told - quick} of ${told} devices it usually takes longer than 2 seconds.`],
    drops && ['Connections get lost', `${lostOf(lost[0], worked).replace(/^./, letter => letter.toUpperCase())} connections end that way, on ${lost[1]} devices.`],
    blurs && ['The picture gets less sharp', `On ${saw - always} of ${saw} devices.`],
    rare && ['Too few use it often', `${often} of ${notes} devices on 3 days or more.`],
  ].filter(Boolean).map(words => ['bad', 'Fix this first', ...words])[0] ?? ['good', 'Nothing urgent', 'It works well',
    isOver ? `More connections got lost than the goal allows, but on fewer than ${COMMON} devices.` : told ? 'That week reached every goal of this part.' : 'That week reached every goal that we could measure.']
  return { why, told, quick, saw, always, often, enough, per, fails, first, is: good => !enough ? 'early' : good ? 'good' : 'bad', late, drops, blurs, rare }
}

function good({ day, weeks, month, isFalse, last }) {
  const title = note => el('div', { class: 'label uses' }, el('h2', {}, 'Is it good?'), el('span', { class: 'soft small' }, weekOf(day) + note))
  if (isFalse) return [title(''), alone('bad', 'These numbers can’t be trusted', 'More reports came than devices were online, so some may be false.')]
  if (!last) return [title(''), alone('early', 'No numbers for that week', 'The numbers didn’t come, or fewer than 5 devices shared a report. We don’t keep numbers from so few, so nobody can be recognised.')]
  const { opened, worked, lost, notes, groups, days, session, rougher, line, computers, app } = last, found = judged(last), { why, told, quick, saw, always, per, enough, is } = found, failed = opened - worked
  const rest = sum(why.slice(3).map(([, [count]]) => count)), most = Math.max(...days, ...session)
  const reasons = [...why.slice(0, 3).map(([id, [count]]) => [FAILED[id], count, per(count)]), ...(rest ? [['Other reasons', rest, per(rest)]] : [])]
  const named = (names, counts) => names.map((name, i) => [name, counts[i]])
  const bySize = [...groups].sort((a, b) => (a.kind === 'others') - (b.kind === 'others') || b.notes - a.notes)
  return [title(`, from ${notes.toLocaleString('en')} devices that share, ${last.first === notes ? 'all' : last.first ? last.first.toLocaleString('en') : 'none'} for the first time${last.isUnchecked ? '. We couldn’t check if some are false.' : ''}`),
    el('div', { class: 'answers' },
      el('section', { class: 'group asks fix' }, stamp(found.first[0], 'big2'), el('div', {}, el('span', { class: 'soft' }, found.first[1]), el('strong', {}, found.first[2]), el('p', { class: 'soft' }, found.first[3]))),
      question(is(!found.fails && !found.late && !found.drops), 'Does it work?', 'halves', `Goals: ${GOALS.worked.join(' of ')} worked, ${GOALS.quick.join(' of ')} devices within 2 seconds, ${GOALS.lost.join(' of ')} lost at most`,
        el('div', {}, opened ? large(outOf(worked, opened), 'openings worked') : large('None', 'Nobody opened a computer that week.'), opened > 0 && meter(worked / opened, GOALS.worked),
          worked > 0 && facts(['Picture within 2 seconds', told ? `${quick} of ${told} devices` : 'Not known'], ['Connection lost', lostOf(lost[0], worked) + (lost[0] ? `, on ${many(lost[1], 'device')}` : '')]),
          groups.length > 0 && rank('Openings that worked, by device', bySize.map(one => [KINDS_THERE[one.kind], one.opened && one.worked / one.opened, one.opened ? outOf(one.worked, one.opened) : 'None']), 1, 'wide3')),
        failed > 0 && rank(enough ? 'Why the others failed, of 100 openings' : failed === 1 ? 'Why the other one failed' : 'Why the others failed', reasons, why[0][1][0], 'long' + (enough && found.fails ? ' topmost' : ''))),
      question(is(!found.rare), 'Is it part of their day?', '', `Goal: ${GOALS.often.join() === '1,2' ? 'half of the' : GOALS.often.join(' of ')} devices open a computer on 3 days or more`, times(weeks),
        el('div', { class: 'thirds lower' },
          el('div', {}, facts(['On 3 days or more', `${found.often} of ${notes} devices`]), facts(['Opened a computer, in four weeks', month === null ? 'Not known' : many(month, 'device')])),
          rank('Days in the week', named(['None', '1 or 2', '3 to 5', '6 or 7'], days), most), rank('Usual session', named(['Under 5 min', '5 to 15 min', '15 to 60 min', 'Longer'], session), most))),
      // Not every app can tell.
      saw > 0 && question(is(!found.blurs), 'Is the picture good?', 'halves', `Goal: ${GOALS.sharp.join(' of ')}`, el('div', {}, large(`${always} of ${saw}`, 'devices always had a sharp picture'), meter(always / saw, GOALS.sharp)),
        rank('Less sharp, for a slow line', named(['Never', 'In some sessions', 'In most'], rougher), saw, 'long')),
      question('', 'How do they use it?', '', '', fromWhat(last) && large(fromWhat(last), `of the ${notes.toLocaleString('en')} devices that share`),
        el('div', { class: 'thirds' },
          el('div', {}, groups.length > 0 && rank('From', bySize.map(one => [KINDS_THERE[one.kind], one.notes]), notes), rank('Where', named(['Same network', 'Another network', 'Both'], line), notes)),
          el('div', {}, rank('To', named(['Mac', 'Windows'], computers), notes), rank('Version', named(['Newest', 'One before', 'Older', 'Not known'], app), notes)),
          rank('What they used', Object.entries(last.used).map(([id, count]) => [USES[id], count]).sort((a, b) => b[1] - a[1]), notes))))]
}
