const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const { once } = require('node:events');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');

const SECRET = 'TESTVNPAYSECRETKEY1234567890';
const TMN = 'PHOTORAIN';

function signVnpay(params) {
    const clean = {};
    for (const key of Object.keys(params).sort()) {
        if (params[key] !== '' && params[key] !== undefined && key !== 'vnp_SecureHash' && key !== 'vnp_SecureHashType') {
            clean[key] = String(params[key]);
        }
    }
    const qs = new URLSearchParams(clean).toString();
    const hash = crypto.createHmac('sha512', SECRET).update(qs, 'utf8').digest('hex');
    return `${qs}&vnp_SecureHash=${hash}`;
}

async function run() {
    const probe = net.createServer().listen(0, '127.0.0.1');
    await once(probe, 'listening');
    const port = probe.address().port;
    await new Promise((r) => probe.close(r));

    const origin = `http://127.0.0.1:${port}`;
    const artifacts = path.join(__dirname, 'artifacts');
    fs.mkdirSync(artifacts, { recursive: true });
    const stateFile = path.join(artifacts, `phase4-browser-state-${process.pid}.json`);
    const storageDir = path.join(artifacts, `phase4-browser-storage-${process.pid}`);
    fs.rmSync(stateFile, { force: true });
    fs.rmSync(storageDir, { recursive: true, force: true });

    const server = spawn(
        process.env.PHP_BIN || 'php',
        ['-S', `127.0.0.1:${port}`, path.join(__dirname, 'phase4-router.php')],
        { stdio: 'ignore', env: { ...process.env, PHASE4_TEST_STATE: stateFile, PHASE4_STORAGE_DIR: storageDir } }
    );

    const browser = await chromium.launch({
        headless: true,
        channel: process.env.BROWSER_CHANNEL || 'msedge',
        args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream'],
    });

    try {
        for (let i = 0; i < 40; i++) {
            try {
                const res = await fetch(`${origin}/index.php`);
                if (res.status === 200) break;
            } catch {
                await new Promise((r) => setTimeout(r, 50));
            }
        }

        const context = await browser.newContext({
            viewport: { width: 1440, height: 1000 },
            permissions: ['camera'],
        });
        const page = await context.newPage();
        const errors = [];
        page.on('pageerror', (err) => errors.push(err.message));
        page.on('response', (res) => { if (res.status() >= 400) errors.push(`${res.status()} ${res.url()}`); });

        // Pair Kiosk A
        const pairRes = await context.request.post(`${origin}/api/kiosk/pair.php`, {
            data: { token: 'a'.repeat(64) },
        });
        assert.equal(pairRes.status(), 200);

        // Step 1-3: create order
        await page.goto(`${origin}/index.php`);
        await page.locator('[data-camera="classic"]').waitFor();
        await page.locator('#next-button').click();
        await page.locator('[data-frame="strip"]').click();
        await page.locator('#next-button').click();
        await page.locator('#next-button').click();
        await page.locator('#payment-qr svg').waitFor();

        const orderCode = (await page.locator('.eyebrow').nth(1).innerText()).replace('ĐƠN DỊCH VỤ ', '').trim();
        const st = await (await context.request.get(`${origin}/api/kiosk/order-status.php?order_code=${orderCode}`)).json();
        const ipnQs = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: String(st.amount_vnd * 100),
            vnp_TxnRef: st.attempt.merchant_reference,
            vnp_TransactionNo: '1488001',
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
        });
        assert.equal((await (await context.request.get(`${origin}/api/payment/vnpay-ipn.php?${ipnQs}`)).json()).RspCode, '00');

        await page.locator('#start-capture-now').waitFor({ timeout: 8000 });
        await page.locator('#start-capture-now').click();

        // Wait for fake webcam capture button to become enabled, then start capture.
        await page.waitForFunction(() => {
            const btn = document.querySelector('#start-capture');
            return btn && !btn.disabled;
        }, { timeout: 10000 });
        await page.locator('#start-capture').click();

        // Wait until shot 3 countdown begins (meaning shot_1 and shot_2 were already saved to IndexedDB!), then reload mid-capture!
        await page.waitForFunction(() => {
            const el = document.querySelector('#shot-count');
            return el && el.textContent.includes('3 / 4');
        }, null, { timeout: 20000 });

        await page.reload();
        await page.locator('#shot-count').waitFor({ timeout: 8000 });
        assert.match(await page.locator('#shot-count').innerText(), /Đã lưu tạm [23]\/4/);

        // Resume remaining shots -> Step 6 Decorate
        await page.waitForFunction(() => {
            const btn = document.querySelector('#start-capture');
            return btn && !btn.disabled;
        }, { timeout: 10000 });
        await page.locator('#start-capture').click();
        await page.locator('#caption').waitFor({ timeout: 15000 });
        await page.locator('#caption').fill('Phase 4 Browser Test');
        await page.locator('[data-color="#f2d8df"]').click();

        // Simulate offline BEFORE clicking Finish -> triggers IndexedDB save + failed sync state.
        await context.setOffline(true);
        await page.locator('#next-button').click();
        await page.locator('#sync-badge').waitFor({ timeout: 8000 });
        await page.waitForFunction(() => {
            const badge = document.querySelector('#sync-badge');
            return badge && badge.textContent.includes('tạm dừng');
        }, { timeout: 10000 });

        // Restore network & reload mid-sync -> resumes and finishes 5/5 + generates real QR!
        await context.setOffline(false);
        await page.reload();
        await page.waitForFunction(() => {
            const badge = document.querySelector('#sync-badge');
            return badge && badge.textContent.includes('Đã lưu đủ 5/5 ảnh');
        }, { timeout: 15000 });
        await page.locator('#download-qr svg').waitFor();
        const galleryHref = await page.locator('#qr-note a').getAttribute('href');
        assert.ok(galleryHref && galleryHref.includes('gallery.php?token='));

        // Mobile 390x844 Gallery check
        const mobilePage = await browser.newPage({ viewport: { width: 390, height: 844 } });
        mobilePage.on('pageerror', (err) => errors.push(err.message));
        await mobilePage.goto(galleryHref);
        await mobilePage.locator('#download-gallery').waitFor({ timeout: 8000 });
        assert.match(await mobilePage.locator('.gallery-detail').innerText(), /Đã lưu đủ 5\/5 ảnh/);
        assert.equal(await mobilePage.locator('.gallery-thumbnails img').count(), 4);
        const imgsLoaded = await mobilePage.evaluate(() =>
            Array.from(document.querySelectorAll('#gallery-content img')).every((img) => img.complete && img.naturalWidth > 0)
        );
        assert.equal(imgsLoaded, true, 'All Gallery images must load cleanly from Storage signed URLs');
        const overflow = await mobilePage.evaluate(() => document.documentElement.scrollWidth > window.innerWidth + 1);
        assert.equal(overflow, false, 'Mobile Gallery must not overflow horizontally');

        // Invalid token Gallery check (zero sample image!)
        await mobilePage.goto(`${origin}/gallery.php?token=invalid`);
        await mobilePage.getByRole('heading', { name: /không hợp lệ/i }).waitFor();
        assert.equal((await mobilePage.content()).includes('sample-friends.jpg'), false);

        assert.deepEqual(errors, [], 'Zero browser JS errors expected');
        console.log('PASS Phase 4 Playwright E2E: fake webcam, IDB mid-capture reload recovery, offline upload & reload sync recovery, 5/5 Storage QR, 390px mobile Gallery');
    } finally {
        await browser.close();
        server.kill();
        await once(server, 'close');
        fs.rmSync(stateFile, { force: true });
        fs.rmSync(storageDir, { recursive: true, force: true });
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
