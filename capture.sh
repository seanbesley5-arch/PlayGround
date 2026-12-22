#!/usr/bin/env bash
set -euo pipefail

CAPTURE_URL="${CAPTURE_URL:-}"
CAPTURE_DIR="${CAPTURE_DIR:-}"
[[ -n "$CAPTURE_URL" ]] || { echo 'CAPTURE_URL is required.' >&2; exit 1; }
[[ -n "$CAPTURE_DIR" ]] || { echo 'CAPTURE_DIR is required.' >&2; exit 1; }

/usr/bin/time -p mkdir -p "$CAPTURE_DIR"
/usr/bin/time -p node <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const { createRequire } = require('node:module')
const runtime = path.join(process.env.HOME, '.local/share/omgithub-playwright')
const playwrightRequire = createRequire(path.join(runtime, 'package.json'))
let chromium
try { ({ chromium } = playwrightRequire('playwright')) } catch (error) {
  console.error(`Browser automation is unavailable: ${error.message}`)
  process.exit(75)
}
const configFile = path.join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json')
let config
try { config = JSON.parse(fs.readFileSync(configFile, 'utf8')) } catch (error) {
  console.error(`Browser configuration is unavailable: ${error.message}`)
  process.exit(75)
}
if (process.platform === 'linux') {
  try { process.env.DISPLAY ||= ':' + fs.readFileSync(path.join(runtime, 'display'), 'utf8').trim() } catch {}
}
const url = process.env.CAPTURE_URL
const output = path.resolve(process.env.CAPTURE_DIR)
const stages = [['desktop', 1280, 800], ['mobile', 390, 844]]
let browser
let defect = false
const infra = error => Object.assign(error, { exitCode: 75 })
const defectError = message => Object.assign(new Error(message), { exitCode: 1 })
async function capture(name, width, height) {
  const started = process.hrtime.bigint()
  const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 })
  page.setDefaultTimeout(20000)
  const errors = []
  page.on('pageerror', error => errors.push(`JavaScript error: ${error.message}`))
  page.on('console', message => { if (message.type() === 'error') errors.push(`Console error: ${message.text()}`) })
  page.on('response', response => {
    if (response.status() >= 400 && new URL(response.url()).origin === new URL(url).origin) {
      errors.push(`HTTP ${response.status()} for ${response.url()}`)
    }
  })
  let response
  try {
    response = await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 45000 })
  } catch (error) {
    await page.close().catch(() => {})
    throw infra(new Error(`Temporary browser/navigation failure (${name}): ${error.message}`))
  }
  if (!response) { await page.close().catch(() => {}); throw infra(new Error(`No navigation response for ${url}`)) }
  if (response.status() >= 500 || response.status() === 429 || response.status() === 408) {
    await page.close().catch(() => {})
    throw infra(new Error(`Temporary HTTP ${response.status()} loading ${url}`))
  }
  if (!response.ok()) errors.push(`HTTP ${response.status()} loading ${url}`)
  try {
    await page.waitForFunction(() => {
      const body = document.body
      if (!body || !body.getClientRects().length) return false
      const text = (body.innerText || '').trim()
      const visual = [...body.querySelectorAll('canvas, img, video, svg')].some(el => {
        const r = el.getBoundingClientRect()
        return r.width > 20 && r.height > 20
      })
      return text.length > 0 || visual
    }, { timeout: 15000 })
  } catch {
    errors.push('No visible rendered content (text or substantial visual element) appeared.')
  }
  await page.evaluate(() => document.fonts?.ready)
  await page.screenshot({ path: path.join(output, `final-${name}.png`), fullPage: false, timeout: 30000 }).catch(error => {
    throw infra(new Error(`Screenshot capture failed (${name}): ${error.message}`))
  })
  await page.close()
  console.log(`Capture ${name} completed in ${(Number(process.hrtime.bigint() - started) / 1e9).toFixed(2)}s`)
  if (errors.length) {
    defect = true
    for (const error of errors) console.error(`[${name}] ${error}`)
  }
}
;(async () => {
  try {
    try { browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }) }
    catch (error) { throw infra(new Error(`Browser could not be launched: ${error.message}`)) }
    for (const stage of stages) await capture(...stage)
  } catch (error) {
    console.error(error.message)
    process.exitCode = error.exitCode || 1
  } finally {
    if (browser) {
      try { await browser.close() }
      catch (error) { console.error(`Browser cleanup failed: ${error.message}`); process.exitCode ||= 75 }
    }
  }
  if (defect) process.exitCode ||= 1
})()
NODE
