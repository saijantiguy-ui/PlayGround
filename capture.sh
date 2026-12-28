#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT_DIR"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory}"
RUNTIME_DIR="${RUNTIME_DIR:?RUNTIME_DIR must point to the worker runtime}"
export CAPTURE_URL CAPTURE_DIR RUNTIME_DIR

run_timed() {
  /usr/bin/time -p "$@"
}

run_timed mkdir -p "$CAPTURE_DIR"
run_timed node --input-type=commonjs - <<'NODE'
const fs = require('node:fs');
const path = require('node:path');
const { createRequire } = require('node:module');
const runtime = path.join(process.env.HOME, '.local/share/omgithub-playwright');
const runtimeRequire = createRequire(path.join(runtime, 'package.json'));
const { chromium } = runtimeRequire('playwright');
const captures = runtimeRequire(path.join(process.env.RUNTIME_DIR, 'scripts/wip-screenshots.cjs'));
captures.instrument({ chromium });
const config = JSON.parse(fs.readFileSync(path.join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'));
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + fs.readFileSync(path.join(runtime, 'display'), 'utf8').trim();
const url = process.env.CAPTURE_URL;
const out = process.env.CAPTURE_DIR;
const transient = error => Object.assign(error, { exitCode: 75 });

(async () => {
  let browser;
  try {
    try {
      browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 });
    } catch (error) {
      throw transient(error);
    }
    for (const [label, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
      let page;
      try {
        try {
          page = await browser.newPage({ viewport: { width, height } });
        } catch (error) {
          throw transient(error);
        }
        page.setDefaultTimeout(25000);
        const pageErrors = [];
        const badResponses = [];
        const origin = new URL(url).origin;
        page.on('pageerror', error => pageErrors.push(error.message));
        page.on('response', response => {
          if (response.status() >= 400 && new URL(response.url()).origin === origin) {
            badResponses.push(`${response.status()} ${response.url()}`);
          }
        });
        let response;
        try {
          response = await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 45000 });
        } catch (error) {
          throw transient(error);
        }
        if (!response?.ok()) {
          const status = response?.status();
          const error = new Error(`Preview returned HTTP ${status ?? 'no response'}: ${url}`);
          if (!status || [408, 429, 500, 502, 503, 504].includes(status)) throw transient(error);
          throw error;
        }
        await page.locator('#game').waitFor({ state: 'visible' });
        // Confirm that the simulation canvas has a real, varied paint frame before saving evidence.
        await page.waitForFunction(() => {
          const canvas = document.querySelector('#game');
          if (!canvas || canvas.width < 2 || canvas.height < 2 || !canvas.getBoundingClientRect().width) return false;
          const ctx = canvas.getContext('2d');
          if (!ctx) return false;
          const { data } = ctx.getImageData(0, 0, canvas.width, canvas.height);
          const colors = new Set();
          const step = Math.max(4, Math.floor((canvas.width * canvas.height) / 4000));
          for (let pixel = 0; pixel < canvas.width * canvas.height; pixel += step) {
            const i = pixel * 4;
            colors.add(`${data[i]},${data[i + 1]},${data[i + 2]}`);
            if (colors.size > 12) return true;
          }
          return false;
        }, { timeout: 25000 });
        await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
        if (pageErrors.length) throw new Error(`Page runtime error (${label}): ${pageErrors.join('; ')}`);
        if (badResponses.length) throw new Error(`Failed same-origin resource (${label}): ${badResponses.join('; ')}`);
        try {
          await page.screenshot({ path: path.join(out, `final-${label}.png`), timeout: 30000 });
        } catch (error) {
          if (error.name === 'TimeoutError' || !browser.isConnected()) throw transient(error);
          throw error;
        }
        console.log(`Captured ${label} ${width}x${height}: ${url}`);
      } catch (error) {
        if (!browser?.isConnected() && error.exitCode !== 75) throw transient(error);
        throw error;
      } finally {
        await page?.close().catch(() => {});
      }
    }
  } catch (error) {
    console.error(error);
    process.exitCode = error.exitCode || 1;
  } finally {
    await browser?.close().catch(error => {
      console.error(error);
      process.exitCode ||= 75;
    });
  }
})();
NODE
