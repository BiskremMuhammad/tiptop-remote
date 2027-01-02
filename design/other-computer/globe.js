'use strict'
/* "Another computer": the glass globe in front of a dark PC. This is the original that every app follows.
   Five pictures, 24 pictures of the PC turning to you, and the points of land, which the app draws itself: so the globe
   can turn at any speed, without a seam. All numbers come from place.json. index.html shows it. */
const Globe = (() => {
  const from = document.currentScript.src.replace(/[^/]*$/, 'pictures/'), load = name => { const one = new Image(); one.src = `${from}${name}.webp`; return one }
  const TURNS = 24, pics = { pc: load('pc'), alone: load('pc-alone'), glass: load('glass'), inside: load('glass-inside'), light: load('light'), turn: [...Array(TURNS)].map((_, i) => load('turn-' + String(i).padStart(2, '0'))) }
  const { camera: M, eye, home, radius: R, on, normal: n, goal, screen, touch } = PLACE, RAD = Math.PI / 180
  const FACE = 127, LEAN = 14                       // at turn 0 the point of light looks at you; the axis leans a little
  const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2], less = (a, b) => a.map((v, i) => v - b[i])
  const ease = (a, b, x) => { x = Math.min(1, Math.max(0, (x - a) / (b - a))); return x * x * (3 - 2 * x) }
  const depth = dot(less(home, on), n)              // how far the globe floats in front of the screen
  // Number k of PLACE.count points that lie evenly on a ball. place.json names the ones on land.
  const land = PLACE.land.map(k => { const z = 1 - 2 * (k + .5) / PLACE.count, a = ((k + .5) * 137.50776405 % 360 - 180) * RAD, c = Math.sqrt(1 - z * z); return [c * Math.cos(a), c * Math.sin(a), z] })

  /** From a place in the world to one in the picture: x and y from 0 to 1, and how far away. */
  const to = p => { const w = M[12] * p[0] + M[13] * p[1] + M[14] * p[2] + M[15]; return [((M[0] * p[0] + M[1] * p[1] + M[2] * p[2] + M[3]) / w + 1) / 2, (1 - (M[4] * p[0] + M[5] * p[1] + M[6] * p[2] + M[7]) / w) / 2, w] }
  const focal = Math.hypot(M[0], M[1], M[2]) / 2    // one in the world is focal / distance of the picture's width

  // Drawing aside, for what needs a mask. Each is kept and used again.
  const sheets = {}
  const sheet = (name, w, h) => { const c = sheets[name] ||= document.createElement('canvas'); w = Math.ceil(w); h = Math.ceil(h); if (c.width !== w || c.height !== h) { c.width = w; c.height = h } const g = c.getContext('2d'); g.setTransform(1, 0, 0, 1, 0, 0); g.globalCompositeOperation = 'source-over'; g.globalAlpha = 1; g.clearRect(0, 0, w, h); return [c, g] }
  const quad = (g, S, H) => { g.beginPath(); screen.forEach(([x, y], i) => g[i ? 'lineTo' : 'moveTo'](x * S, y * H)); g.closePath() }

  /** Adds the points of one side (1 near, -1 far) to a path and returns the point of light: x, y, radius, towards you. */
  function points(path, S, H, at, turn, side, { grow = 1, mirror = false, cut = false } = {}) {
    const t = (turn - FACE) * RAD, c = Math.cos(t), s = Math.sin(t), cl = Math.cos(LEAN * RAD), sl = Math.sin(LEAN * RAD), mid = to(at)
    const put = (q, size, only) => {
      const x = c * q[0] - s * q[1], y = s * q[0] + c * q[1], v = [x, cl * y - sl * q[2], sl * y + cl * q[2]]
      if (mirror) { const d = 2 * dot(v, n); v[0] -= d * n[0]; v[1] -= d * n[1]; v[2] -= d * n[2] }
      const p = [at[0] + R * v[0], at[1] + R * v[1], at[2] + R * v[2]]; if (cut && dot(less(p, on), n) < 0) return null      // already inside the screen
      const e = less(eye, p), f = dot(v, e) / Math.hypot(...e); if (only && ((f > 0 ? 1 : -1) !== only || only < 0 && f > -.16)) return null
      const [X, Y, W] = to(p); return [X * S, Y * H, focal / W * S * size, f, Math.atan2((Y - mid[1]) * H, (X - mid[0]) * S)]
    }
    for (const q of land) { const k = put(q, PLACE.dot * grow, side); if (!k) continue; const [x, y, a, f, w] = k, b = a * Math.max(.58, Math.abs(f)); path.moveTo(x + b * Math.cos(w), y + b * Math.sin(w)); path.ellipse(x, y, b, a, w, 0, 7) }
    return put(PLACE.light, .042)
  }
  function glow(g, x, y, r, alpha, stops) { const k = g.createRadialGradient(x, y, 0, x, y, r); stops.forEach(stop => k.addColorStop(...stop)); g.globalAlpha = alpha; g.fillStyle = k; g.beginPath(); g.arc(x, y, r, 0, 7); g.fill(); g.globalAlpha = 1 }
  /** A wide, soft shadow on the ground or on the keys. */
  function shade(g, S, H, place, wide, deep, alpha, colour) { const [x, y, w] = to(place), k = focal / w * S; g.save(); g.translate(x * S, y * H); g.scale(wide * k, deep * k); const f = g.createRadialGradient(0, 0, 0, 0, 0, 1); for (const [s, v] of [[0, 1], [.35, .72], [.6, .33], [.8, .1], [1, 0]]) f.addColorStop(s, `rgb(${colour}/${Math.max(0, v * alpha)})`); g.fillStyle = f; g.fillRect(-1, -1, 2, 2); g.restore() }

  /** One moment, as wide as `size`, 4/5 as high.
      turn: degrees. rise: -1 to 1. into: 0 floats, 1 is inside the screen. open: their screen spreads, 0 to 1. face: the PC turns to you, 0 to 1. */
  function draw(g, x, y, size, { turn = 0, rise = 0, into = 0, open = 0, face = 0, dark = true, ground = true } = {}) {
    const S = size, H = S * .8, colour = dark ? '0 0 0' : '74 48 32', strong = dark ? .55 : .34
    // First from the corner to its place before the screen, then straight in
    const side = ease(0, .58, into), near = 1 - side, sink = ease(.12, 1, into) * (depth + R + .02)
    const at = home.map((v, i) => v + (goal[i] - v + n[i] * depth) * side - n[i] * sink + (i === 2 ? rise * .06 * near : 0))
    g.save(); g.translate(x, y)
    if (ground && face < 1) { shade(g, S, H, [0, -.7, 0], 4.4, 1.15, strong * (1 - face), colour); shade(g, S, H, [home[0] + .35, -1.2, 0], 1.5 + rise * .08, .5 + rise * .03, (strong * .8 - rise * .05) * near * (1 - face), colour) }
    if (face > 0) { if (ground) shade(g, S, H, [0, -.9, 0], 4.4, 1.15, strong * face * .9, colour); g.drawImage(pics.turn[Math.round(face * (TURNS - 1))], 0, 0, S, H); g.restore(); return }

    g.drawImage(pics.pc, 0, 0, S, H)
    if (side > 0) { g.globalAlpha = side; g.drawImage(pics.alone, 0, 0, S, H); g.globalAlpha = 1 }                              // its light leaves the keys with it
    if (near > .02) shade(g, S, H, [home[0] + .08, -1.95, .14], .95 + rise * .06, .3 + rise * .02, (.3 - rise * .16) * near, '0 0 0')   // closer to the keys, darker on the keys
    if (into < .98) {                                                                                                             // its reflection in the screen, small, so that it is soft
      const q = 84 / S, [c, m] = sheet('mirror', 84, H * q), path = new Path2D(); m.scale(q, q)
      const l = points(path, S, H, at.map((v, i) => v - 2 * n[i] * dot(less(at, on), n)), turn, 1, { grow: 1.5, mirror: true }); m.fillStyle = 'rgb(226 112 52)'; m.fill(path)
      if (l && l[3] > 0) glow(m, l[0], l[1], S * .05, .9, [[0, 'rgb(255 190 130)'], [1, 'rgb(255 140 70/0)']])
      g.save(); quad(g, S, H); g.clip(); g.globalAlpha = .34 * (1 - ease(.5, .95, into)); g.imageSmoothingQuality = 'high'; g.drawImage(c, 0, 0, S, H); g.restore()
    }
    if (open > 0) {                                                                                                               // their screen spreads from where the globe went in
      const tx = touch[0] * S, ty = touch[1] * H, r = Math.max(1, open * S * 1.02), [c, m] = sheet('open', S, H); m.drawImage(pics.turn[0], 0, 0, S, H)
      if (open < 1) { m.globalCompositeOperation = 'destination-in'; const f = m.createRadialGradient(tx, ty, 0, tx, ty, r); f.addColorStop(0, '#000'); f.addColorStop(.72, '#000'); f.addColorStop(1, 'rgb(0 0 0/0)'); m.fillStyle = f; m.fillRect(0, 0, S, H) }
      g.drawImage(c, 0, 0, S, H)
      if (open < 1) { g.save(); quad(g, S, H); g.clip(); g.globalCompositeOperation = 'lighter'; const f = g.createRadialGradient(tx, ty, r * .5, tx, ty, r * 1.02); f.addColorStop(0, 'rgb(255 160 90/0)'); f.addColorStop(.62, `rgb(255 170 105/${.55 * (1 - open)})`); f.addColorStop(1, 'rgb(255 140 70/0)'); g.fillStyle = f; g.fillRect(0, 0, S, H); g.restore() }
    }
    if (into < 1) {
      g.save(); const gone = sink - depth                                                                                        // what is inside the screen is cut off
      if (gone > 0) { const q = to(at.map((v, i) => v + n[i] * gone)); g.beginPath(); g.arc(q[0] * S, q[1] * H, focal / q[2] * S * Math.sqrt(Math.max(0, R * R - gone * gone)), 0, 7); g.clip() }
      const b = to(at), lay = (centre, [x0, y0, x1, y1]) => { const a = to(centre), z = a[2] / b[2]; return [(b[0] - (a[0] - x0) * z) * S, (b[1] - (a[1] - y0) * z) * H, (x1 - x0) * z * S, (y1 - y0) * z * H] }
      const box = lay(home, PLACE.glass); if (side < 1) g.drawImage(pics.glass, ...box)
      if (side > 0) { g.globalAlpha = side; g.drawImage(pics.inside, ...lay(goal.map((v, i) => v + n[i] * depth), PLACE.glassInside)); g.globalAlpha = 1 }
      const cut = into > 0, back = new Path2D(); points(back, S, H, at, turn, -1, { cut }); g.globalAlpha = .8; g.fillStyle = 'rgb(172 74 26)'; g.fill(back); g.globalAlpha = 1
      const front = new Path2D(), l = points(front, S, H, at, turn, 1, { cut }), left = Math.floor(box[0]), up = Math.floor(box[1]), [c, m] = sheet('front', box[2] + 2, box[3] + 2)
      m.translate(-left, -up); m.fill(front); m.globalCompositeOperation = 'source-in'; m.drawImage(pics.light, ...box); g.drawImage(c, left, up)
      if (l) { const v = ease(-.15, .2, l[3]); g.save(); g.globalCompositeOperation = 'lighter'; glow(g, l[0], l[1], l[2] * 5.2, .25 + .6 * v, [[0, 'rgb(255 170 100/.75)'], [.3, 'rgb(255 140 70/.25)'], [1, 'rgb(255 130 60/0)']]); g.restore(); g.globalAlpha = .45 + .55 * v; g.fillStyle = v > .5 ? '#fff3e2' : '#ffb987'; g.beginPath(); g.arc(l[0], l[1], l[2] * (.75 + .25 * v), 0, 7); g.fill(); g.globalAlpha = 1 }
      g.restore()
    }
    g.restore()
  }

  /** How it moves. `pace` is set from outside, in degrees a second; `step` gives the moment to draw. */
  const PACE = { rest: 8, typing: digits => 26 + digits * 16, waiting: 190 }
  class Motion {
    constructor(calm) { this.calm = calm; this.back() }
    /** Back to floating, also when it was on its way in. */
    back() { this.angle ??= 0; this.speed = PACE.rest; this.pace = PACE.rest; this.clock ??= 0; this.stop = null; this.time = -1; this.dive = 0; this.rate = 1; this.there = false }
    /** They allowed it: it slows down until the light is in front, then goes in. */
    enter() { if (this.stop || this.time >= 0) return; if (this.calm) { this.angle = 0; this.time = 0; return } let way = 360 - this.angle % 360; if (way < 110) way += 360; this.stop = { from: this.angle % 360, way, x: 0, long: Math.min(2, Math.max(1.1, 2 * way / this.speed)) } }
    /** The first picture of their screen is there: what is left goes 3 times as fast, only the last 0.8 seconds through the screen don't. Without it nobody goes in. */
    picture() { this.there = true }
    get done() { return this.dive >= 1 }
    /** It faces you and waits for their picture. */
    get holds() { return !this.there && this.time > (this.calm ? .2 : 2.25) }
    step(seconds) {
      const dt = Math.min(.05, seconds)
      if (this.calm) { if (this.time >= 0) { this.time += dt; if (this.there && this.time > .3) this.dive = 1 } return { turn: 0, rise: 0, into: this.time < 0 ? 0 : 1, open: this.time < 0 ? 0 : 1, face: this.time > .1 ? 1 : 0, dive: this.dive } }
      this.clock += dt; this.rate += ((this.there ? 3 : 1) - this.rate) * Math.min(1, dt * 8); const fast = dt * this.rate
      if (this.stop) { const s = this.stop; s.x = Math.min(1, s.x + fast / s.long); this.angle = s.from + s.way * (1 - (1 - s.x) ** 2); if (s.x === 1) { this.stop = null; this.angle = 0; this.time = 0 } }
      else if (this.time >= 0) { this.time += fast; if (this.there && this.time > 1.8) this.dive = Math.min(1, this.dive + dt / .8) }
      else { this.speed += (this.pace - this.speed) * Math.min(1, dt * 2.4); this.angle += this.speed * dt }
      const t = this.time; return { turn: this.angle, rise: Math.sin(this.clock * 2 * Math.PI / 6.4), into: ease(0, 1.3, t), open: ease(.8, 1.65, t), face: ease(1.35, 2.25, t), dive: ease(0, 1, this.dive) }
    }
  }
  /** Where the picture stands on the way through the screen, until that fills the page: x, y, width. */
  function dive(x, y, size, wide, high, k) { const f = PLACE.faced, last = Math.max(wide / f[2], high / (f[3] * .8)) * 1.03, S = size + (last - size) * k ** 1.6, q = last === size ? k : (S - size) / (last - size); return [x + (wide / 2 - (f[0] + f[2] / 2) * last - x) * q, y + (high / 2 - (f[1] + f[3] / 2) * last * .8 - y) * q, S] }

  /* Every picture is unpacked, and drawn once unseen, before the globe appears. Else the way in stops for 0.2 seconds. */
  const unpack = async () => { const all = [...Object.keys(pics).filter(k => k !== 'turn').map(k => [pics, k]), ...pics.turn.map((_, k) => [pics.turn, k])]; await Promise.all(all.map(async ([box, k]) => { await box[k].decode(); box[k] = await createImageBitmap(box[k]) })) }
  const warm = g => { g.save(); g.globalAlpha = .004; for (const one of Object.values(pics).flat()) g.drawImage(one, 0, 0, 8, 8); draw(g, 0, 0, g.canvas.width * .6, { into: .6, open: .5 }); g.restore(); g.clearRect(0, 0, g.canvas.width, g.canvas.height) }
  return { draw, dive, warm, Motion, PACE, ready: unpack() }
})()
