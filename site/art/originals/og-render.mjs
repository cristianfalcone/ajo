import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'
const base = 'http://localhost:5190'
const font = f => `${base}/node_modules/@fontsource-variable/${f}`
const html = `<!doctype html><html><head><style>
@font-face { font-family: F; src: url(${font('fraunces/files/fraunces-latin-standard-normal.woff2')}) format('woff2'); font-weight: 100 900; }
@font-face { font-family: F; font-style: italic; src: url(${font('fraunces/files/fraunces-latin-standard-italic.woff2')}) format('woff2'); font-weight: 100 900; }
@font-face { font-family: S; src: url(${font('dm-sans/files/dm-sans-latin-standard-normal.woff2')}) format('woff2'); font-weight: 100 1000; }
html, body { margin: 0; }
.card { position: relative; width: 1200px; height: 630px; overflow: hidden; color: #f3eadf;
  background: radial-gradient(130% 110% at 88% -10%, #56648a 0%, #3a4868 32%, #2a3550 64%, #1c2436 100%); }
.dune { position: absolute; left: 0; right: 0; bottom: 0; height: 170px;
  background: linear-gradient(104deg, rgb(255 250 236 / 0) 22%, rgb(255 250 236 / .5) 40%, rgb(255 250 236 / 0) 52%), linear-gradient(180deg, #f0e3c4 0%, #dcc69c 18%, #c3a877 45%, #a88d60 75%, #8c744f 100%);
  -webkit-mask: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 1440 240' preserveAspectRatio='none'%3E%3Cpath d='M0 196C300 214 620 196 900 142C1120 100 1300 58 1440 36V240H0Z'/%3E%3C/svg%3E") 0 0/100% 100% no-repeat; }
.copy { position: absolute; left: 80px; top: 118px; width: 640px; }
.eyebrow { font: 500 15px/1 S; letter-spacing: .3em; text-transform: uppercase; color: #cfd4e3; opacity: .85; }
h1 { margin: 26px 0 0; font: 340 82px/1 F; letter-spacing: -.02em; font-variation-settings: 'opsz' 60; }
h1 em { display: block; font-style: italic; background: linear-gradient(105deg, #b39463 0%, #e9d6ae 30%, #fbf2de 42%, #d8bf8f 58%, #b59a6a 80%); -webkit-background-clip: text; color: transparent; padding-bottom: 8px; }
p { margin: 26px 0 0; font: 400 24px/1.45 S; color: #d7dbe7; width: 560px; }
img { position: absolute; right: 60px; top: 150px; width: 430px; filter: drop-shadow(0 24px 30px rgb(8 12 24 / .4)); }
.star { position: absolute; width: 12px; height: 12px; background: #efe0c0; clip-path: polygon(50% 0, 60% 40%, 100% 50%, 60% 60%, 50% 100%, 40% 60%, 0 50%, 40% 40%); filter: drop-shadow(0 0 6px #efe0c0); }
</style></head><body><div class="card">
<span class="star" style="left:760px;top:70px"></span><span class="star" style="left:1080px;top:60px;transform:scale(1.4)"></span><span class="star" style="left:1130px;top:300px;transform:scale(.8)"></span><span class="star" style="left:640px;top:520px;transform:scale(.7)"></span>
<div class="copy"><div class="eyebrow">Ajo · ajo.dev</div><h1>Small pieces,<em>a whole application.</em></h1><p>A UI library built on generators, and a small platform to run it on your own shore.</p></div>
<img src="${base}/art/mascot-hello.webp"><div class="dune"></div></div></body></html>`
const browser = await chromium.connectOverCDP('http://127.0.0.1:9333')
const page = await (await browser.newContext({ viewport: { width: 1200, height: 630 } })).newPage()
await page.goto(base + '/robots.txt')
await page.setContent(html, { waitUntil: 'networkidle' })
await page.evaluate(() => document.fonts.ready)
await page.waitForTimeout(400)
await page.screenshot({ path: fileURLToPath(new URL('../../public/og.jpg', import.meta.url)), type: 'jpeg', quality: 90 })
await browser.close()
