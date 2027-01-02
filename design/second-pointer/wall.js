'use strict'
/* Puts a wallpaper on the screens of a computer, for index.html and for drawings. The apps don't need it: their picture of a computer has its wallpaper already. */
const wall = (() => {
  const kept = {}, mix = (a, b, k) => a + (b - a) * k
  // From a place on a flat square to one in the four corners, as a camera sees it
  const camera = ([a, b, c, d]) => {
    const dx = b[0] - c[0], ex = d[0] - c[0], sx = a[0] - b[0] + c[0] - d[0], dy = b[1] - c[1], ey = d[1] - c[1], sy = a[1] - b[1] + c[1] - d[1], n = dx * ey - ex * dy, g = (sx * ey - ex * sy) / n, h = (dx * sy - sx * dy) / n
    return (u, v) => { const w = g * u + h * v + 1; return [((b[0] - a[0] + g * b[0]) * u + (d[0] - a[0] + h * d[0]) * v + a[0]) / w, ((b[1] - a[1] + g * b[1]) * u + (d[1] - a[1] + h * d[1]) * v + a[1]) / w] }
  }
  function three(g, img, s, t) {                                     // one triangle, a hair larger, so that no seam shows
    const mx = (t[0][0] + t[1][0] + t[2][0]) / 3, my = (t[0][1] + t[1][1] + t[2][1]) / 3; g.save(); g.beginPath()
    for (const [x, y] of t) { const l = Math.hypot(x - mx, y - my) || 1; g.lineTo(x + (x - mx) / l * 1.2, y + (y - my) / l * 1.2) } g.closePath(); g.clip()
    const [[a, b], [c, d], [e, f]] = s, n = (c - a) * (f - b) - (e - a) * (d - b), [[A, B], [C, D], [E, F]] = t, m = ((C - A) * (f - b) - (E - A) * (d - b)) / n, o = ((D - B) * (f - b) - (F - B) * (d - b)) / n, p = ((E - A) * (c - a) - (C - A) * (e - a)) / n, q = ((F - B) * (c - a) - (D - B) * (e - a)) / n
    g.transform(m, o, p, q, A - m * a - p * b, B - o * a - q * b); g.drawImage(img, 0, 0); g.restore()
  }
  return (g, x, y, size, style, img) => {
    size = Math.round(size); const key = `${style} ${size}`; let c = kept[key]
    if (!c) {
      c = kept[key] = document.createElement('canvas'); c.width = size; c.height = Math.round(size * .8); const t = c.getContext('2d')
      for (const { points: p, ratio, corner } of POINTER.faces[style]) {
        const H = size * .8, n = p.length / 4 - 1, P = k => [p[k] * size, p[k + 1] * H], parts = [...Array(n)].map((_, i) => camera([P(i * 4), P(i * 4 + 4), P(i * 4 + 6), P(i * 4 + 2)])), at = (u, v) => { const i = Math.min(n - 1, Math.floor(u * n)); return parts[i](u * n - i, v) }
        t.save(); t.beginPath(); const ry = corner * ratio > .2 ? corner : corner * ratio; for (const [cu, cv, a] of [[1, 0, -90], [1, 1, 0], [0, 1, 90], [0, 0, 180]]) for (let k = 0; k <= 8; k++) { const w = (a + k * 11.25) * Math.PI / 180; t.lineTo(...at(Math.min(.99999, Math.max(0, mix(corner, 1 - corner, cu) + corner * Math.cos(w))), mix(ry, 1 - ry, cv) + ry * Math.sin(w))) } t.closePath(); t.clip()
        const iw = img.width, ih = img.height, cw = Math.min(iw, ih * ratio), ch = cw / ratio, from = (u, v) => [(iw - cw) / 2 + u * cw, (ih - ch) / 2 + v * ch], U = Math.max(12, n), V = 8
        for (let i = 0; i < U; i++) for (let j = 0; j < V; j++) { const a = [i / U, j / V], b = [(i + 1) / U - 1e-7, j / V], d = [(i + 1) / U - 1e-7, (j + 1) / V], e = [i / U, (j + 1) / V]; for (const q of [[a, b, d], [a, d, e]]) three(t, img, q.map(w => from(...w)), q.map(w => at(...w))) }
        t.restore()
      }
    }
    g.drawImage(c, x, y, size, size * .8)
  }
})()
