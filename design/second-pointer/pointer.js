'use strict'
/* "Let someone connect": a second pointer that comes to your own computer. This is the original that every app follows.
   16 pictures from "floats outside" to "lies on the screen", each dark and lit, and your own small one. The app draws
   them over the picture of the computer as it rests; where that one's screen is comes from place.json. */
const Pointer = (() => {
  const from = document.currentScript.src.replace(/[^/]*$/, 'pictures/'), load = name => { const one = new Image(); one.src = `${from}${name}.webp`; return one }
  const N = 16, pics = [...['dark', 'lit'].flatMap(kind => [...Array(N)].map((_, i) => `${kind}-${String(i).padStart(2, '0')}`)), 'own'].map(load), OWN = 2 * N
  const mix = (a, b, k) => a + (b - a) * k, clamp = x => Math.min(1, Math.max(0, x))
  const bezier = (x1, y1, x2, y2) => x => { let t = x; for (let i = 0; i < 6; i++) { const u = 1 - t, X = 3 * u * u * t * x1 + 3 * u * t * t * x2 + t ** 3, d = 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2); if (d) t = clamp(t - (X - x) / d) } const u = 1 - t; return 3 * u * u * t * y1 + 3 * u * t * t * y2 + t ** 3 }
  const GLIDE = bezier(.3, .9, .3, 1)

  /** A place on the screen, u to the right and v down, as x and y of the picture. */
  const on = ([a, b, c, d], u, v) => [0, 1].map(i => mix(mix(a[i], b[i], u), mix(d[i], c[i], u), v))
  /** Where the point is: 0 floats outside, 1 touches the edge, 2 is on the screen. Below 0 it is further away. */
  function spot({ screen, edge }, at, high) {
    const inside = on(screen, .56, .3), touch = [edge - .012, on(screen, 1, .34)[1]], out = [edge + .2 * high / .24 + .03, touch[1] - .05]
    return at > 1 ? [0, 1].map(i => mix(touch[i], inside[i], at - 1)) : [0, 1].map(i => mix(out[i], touch[i], at))
  }
  /** One moment over the picture of a computer, which is as wide as `size` and 4/5 as high. style: like "laptop-pro".
      at: see spot. lit, shown: 0 to 1. rise: -1 to 1. was, k: with reduced motion the moment before, and how far it is over. */
  function draw(g, x, y, size, style, { at = 0, lit = 0, shown = 1, rise = 0, was = null, k = 1, dark = true } = {}) {
    if (was && k < 1) { draw(g, x, y, size, style, { ...was, shown: was.shown * (1 - k), dark }); shown *= k }
    const S = size, H = S * .8, place = POINTER.styles[style], q = place.screen, tall = (q[3][1] - q[0][1] + q[2][1] - q[1][1]) * .4, high = Math.min(.24, tall * .62), wide = high * POINTER.ratio
    const [tx, ty] = spot(place, at, high), away = clamp(1 - at), px = tx * S, py = ty * H + rise * .012 * S * away
    const put = (i, X, Y, big, alpha) => { if (alpha <= 0) return; const [a, b] = POINTER.tips[i], w = wide * big * S, h = high * big * S; g.globalAlpha = alpha; g.drawImage(pics[i], X - a * w, Y - b * h, w, h) }
    g.save(); g.translate(x, y); g.imageSmoothingQuality = 'high'
    const mine = on(q, .2, .58); put(OWN, mine[0] * S, mine[1] * H, .42, .9)
    if (shown <= 0) { g.restore(); return }
    if (lit > 0) {                                                                     // its light on the screen, and only there
      g.save(); g.beginPath(); q.forEach(([a, b], i) => g[i ? 'lineTo' : 'moveTo'](a * S, b * H)); g.closePath(); g.clip(); g.globalCompositeOperation = 'lighter'
      const cx = px + wide * S * .4, cy = py + high * S * .45, r = high * S * 1.9, f = g.createRadialGradient(cx, cy, 0, cx, cy, r); for (const [s, v] of [[0, .62], [.3, .36], [.6, .12], [1, 0]]) f.addColorStop(s, `rgb(226 112 52/${v * lit * shown})`)
      g.fillStyle = f; g.fillRect(cx - r, cy - r, 2 * r, 2 * r); g.restore()
    }
    if (away > 0) {                                                                    // its soft shadow on the ground, as long as it is outside
      const a = (dark ? .4 : .2) * away * shown * (1 - rise * .12); g.save(); g.translate(px + wide * S * .5, place.floor * H); g.scale(wide * S * .8, wide * S * .17)
      const f = g.createRadialGradient(0, 0, 0, 0, 0, 1); for (const [s, v] of [[0, 1], [.35, .72], [.6, .33], [.8, .1], [1, 0]]) f.addColorStop(s, `rgb(${dark ? '0 0 0' : '74 48 32'}/${v * a})`); g.fillStyle = f; g.fillRect(-1, -1, 2, 2); g.restore()
    }
    const i = Math.round(clamp(at / 2) * (N - 1)); put(i, px, py, 1, shown); put(N + i, px, py, 1, shown * clamp(lit)); g.restore()
  }

  /** How it moves. `to` takes the name of what happens, `step` gives the moment to draw. Nothing in the app waits for it. */
  const STATE = { none: { at: -.5, lit: 0, shown: 0 }, wait: { at: 0, lit: 0, shown: 1 }, ask: { at: 1, lit: .35, shown: 1 }, in: { at: 2, lit: 1, shown: 1 }, left: { at: -.5, lit: 0, shown: 0 } }
  const LONG = { none: 0, wait: .5, ask: .5, in: .6, left: .5 }
  class Motion {
    constructor(calm) { this.calm = calm; this.state = 'none'; this.now = { ...STATE.none }; this.from = this.now; this.time = 1; this.clock = 0 }
    to(state) { if (state === this.state || state === 'left' && this.state === 'none') return; this.state = state; this.from = { ...this.now }; this.time = 0 }
    /** For a still picture. */
    set(state, over = {}) { this.state = state; this.now = { ...STATE[state], ...over }; this.from = this.now; this.time = 9 }
    get still() { return this.time >= Math.max(.2, LONG[this.state]) && this.now.shown === 0 }
    step(seconds) {
      const dt = Math.min(.05, seconds), goal = STATE[this.state]; this.time += dt
      if (this.calm) { const k = clamp(this.time / .2); if (k === 1) this.now = { ...goal }; return k < 1 ? { ...goal, rise: 0, was: this.from, k } : { ...goal, rise: 0 } }
      this.clock += dt; if (this.time < 9) { const k = LONG[this.state] ? GLIDE(clamp(this.time / LONG[this.state])) : 1; for (const one of ['at', 'lit', 'shown']) this.now[one] = mix(this.from[one], goal[one], k) }
      return { ...this.now, rise: Math.sin(this.clock * 2 * Math.PI / 6.4) }
    }
  }
  // Every picture is unpacked before the first one shows
  const unpack = async () => { await Promise.all(pics.map(async (one, i) => { await one.decode(); pics[i] = await createImageBitmap(one) })) }
  return { draw, Motion, ready: unpack() }
})()
