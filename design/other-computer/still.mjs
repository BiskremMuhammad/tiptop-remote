// The globe as one picture, for the places beside the middle, the list and the first page: pictures/still.webp
// node still.mjs FOLDER_WITH_PLAYWRIGHT_CORE PATH_TO_CHROME
import { createRequire } from 'module'
import fs from 'fs'
const { chromium } = createRequire(process.argv[2] + '/')('playwright-core'), here = new URL('.', import.meta.url)
const browser = await chromium.launch({ executablePath: process.argv[3], args: ['--allow-file-access-from-files'] }), page = await browser.newPage()
await page.goto(new URL('index.html', here).href); await page.evaluate(() => Globe.ready)
const url = await page.evaluate(() => { const c = document.createElement('canvas'); c.width = 1100; c.height = 880; Globe.draw(c.getContext('2d'), 0, 0, 1100, { ground: false }); return c.toDataURL('image/webp', .92) })
fs.writeFileSync(new URL('pictures/still.webp', here), Buffer.from(url.split(',')[1], 'base64')); await browser.close()
