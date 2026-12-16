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

    let browser;
    try {
        browser = await chromium.launch({
            headless: true,
            channel: process.env.BROWSER_CHANNEL || 'msedge',
            args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream'],
        });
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
        let expectedErrorPath = null;
        page.on('pageerror', (err) => errors.push(err.message));
        page.on('response', (res) => {
            if (res.status() >= 400) {
                if (expectedErrorPath && res.url().includes(expectedErrorPath) && res.status() === 503) {
                    return;
                }
                errors.push(`${res.status()} ${res.url()}`);
            }
        });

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
        assert.equal(await page.locator('[data-frame="strip"]').getAttribute('aria-pressed'), 'true');
        await page.getByRole('button', { name: 'Tiếp tục', exact: true }).click();
        assert.equal(await page.locator('[data-layout]').count(), 2);
        assert.equal(await page.locator('.frame-heading h1').innerText(), 'Chọn 1 khung');
        await page.locator('[data-layout="triple"]').click();
        await page.locator('#next-button').click();
        assert.equal(await page.locator('.frame-heading h1').innerText(), 'Chọn 1 frame');
        await page.locator('[data-template="landscape"]').click();
        await page.locator('#next-button').click();
        await page.locator('#next-button').click();
        await page.locator('#payment-qr svg').waitFor();

        const orderCode = (await page.locator('.eyebrow').nth(1).innerText()).replace('ĐƠN DỊCH VỤ ', '').trim();
        const st = await (await context.request.get(`${origin}/api/kiosk/order-status.php?order_code=${orderCode}`)).json();
        assert.equal(Number(st.amount_vnd), 80000);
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
        assert.ok(await page.locator('.print-preview').evaluate(canvas => canvas.width > canvas.height),
            'Selected landscape template survives a reload during capture');
        assert.equal(await page.locator('[data-shot][aria-pressed="true"]').count(), 3);
        await page.locator('[data-shot="3"]').click();
        assert.equal(await page.locator('[data-shot="3"]').getAttribute('aria-pressed'), 'true');
        const checkbox = page.locator('#social-consent');
        assert.equal(await checkbox.isChecked(), false);
        await checkbox.check();
        await checkbox.uncheck();
        assert.equal(await checkbox.isChecked(),false);
        await checkbox.check();
        await page.locator('#caption').fill('Phase 4 Browser Test');
        await page.locator('[data-color="#f2d8df"]').click();

        assert.equal(await checkbox.isChecked(), true);
        // Simulate offline BEFORE clicking Finish -> triggers IndexedDB save + failed sync state.
        await context.setOffline(true);
        await page.locator('#next-button').click();
        await page.locator('#sync-badge').waitFor({ timeout: 8000 });
        await page.waitForFunction(() => {
            const badge = document.querySelector('#sync-badge');
            return badge && badge.textContent.includes('tạm dừng');
        }, { timeout: 10000 });

        // Restore network -> enable drop-next-finalize right before reload so server commits link 1
        // while client receives 503 dropped response!
        await context.setOffline(false);
        expectedErrorPath = '/api/kiosk/finalize-session.php';
        await context.request.get(`${origin}/__test/drop-next-finalize?on=1`);
        await page.reload();
        await page.locator('#retry-sync-btn').waitFor({ timeout: 10000 });
        await page.waitForFunction(() => {
            const btn = document.querySelector('#retry-sync-btn');
            const badge = document.querySelector('#sync-badge');
            return btn && !btn.disabled && !btn.hidden && badge && badge.textContent.includes('tạm dừng');
        }, { timeout: 12000 });
        // Session is still 'step 6' with #handoff-sync-btn visible; reload now recovers lost QR via recover_lost_qr=true!
        expectedErrorPath = null;
        await page.route('**/api/kiosk/finalize-session.php', async route => {
            assert.equal(route.request().postDataJSON().social_consent,true);
            const response = await route.fetch();
            const json = await response.json();
            assert.equal(json.print_job.status, 'printed');
            json.print_job.status = 'queued';
            await route.fulfill({ response, json });
        }, { times: 1 });
        await page.reload();
        await page.waitForFunction(() => {
            const badge = document.querySelector('#sync-badge');
            return badge && badge.textContent.includes('Đã lưu đủ 5/5 ảnh');
        }, { timeout: 15000 });
        await page.locator('#download-qr svg').waitFor();
        assert.match(await page.locator('#print-notice').innerText(), /Lệnh in đang chờ/);
        const originalLink = await page.locator('#qr-note a').getAttribute('href');
        await page.locator('#print-notice').filter({hasText:'Đã mô phỏng in'}).waitFor({timeout:12000});
        assert.equal(await page.locator('#qr-note a').getAttribute('href'), originalLink);
        assert.equal(await page.locator('#download-strip').count(), 0);
        assert.equal(await page.getByRole('button', {name:/PNG/i}).count(), 0);
        assert.match(await page.locator('#print-notice').innerText(), /Đã mô phỏng in 2 bản/);
        const galleryHref = await page.locator('#qr-note a').getAttribute('href');
        assert.ok(galleryHref && galleryHref.includes('gallery?token='));

        // Issue 2 regression: start another paid session, pause offline, verify #handoff-sync-btn
        // does NOT reset Kiosk when handoff API fails (503), then succeeds & resets when healthy.
        await page.locator('#new-session').click();
        await page.locator('[data-camera="classic"]').waitFor();
        await page.locator('#next-button').click();
        await page.locator('[data-frame="grid"]').click();
        assert.equal(await page.locator('[data-frame="grid"]').getAttribute('aria-pressed'), 'true');
        await page.getByRole('button', { name: 'Tiếp tục', exact: true }).click();
        await page.locator('[data-layout="standard"]').click();
        await page.locator('#next-button').click();
        await page.locator('[data-template="landscape"]').click();
        await page.locator('#next-button').click();
        await page.locator('#next-button').click();
        await page.locator('#payment-qr svg').waitFor();
        const order2Code = (await page.locator('.eyebrow').nth(1).innerText()).replace('ĐƠN DỊCH VỤ ', '').trim();
        const st2 = await (await context.request.get(`${origin}/api/kiosk/order-status.php?order_code=${order2Code}`)).json();
        assert.equal(Number(st2.amount_vnd), 100000);
        const ipn2Qs = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: String(st2.amount_vnd * 100),
            vnp_TxnRef: st2.attempt.merchant_reference,
            vnp_TransactionNo: '1488002',
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
        });
        assert.equal((await (await context.request.get(`${origin}/api/payment/vnpay-ipn.php?${ipn2Qs}`)).json()).RspCode, '00');
        await page.locator('#start-capture-now').waitFor({ timeout: 8000 });
        await page.locator('#start-capture-now').click();
        await page.locator('#skip-capture-test').waitFor({ timeout: 10000 });
        await page.locator('#skip-capture-test').click();
        await page.locator('#caption').waitFor({ timeout: 25000 });

        assert.equal(await checkbox.isChecked(),false);
        assert.equal(await page.locator('[data-shot]').count(), 0);
        assert.equal(await page.locator('.print-preview').evaluate(canvas => canvas.width), 1440);
        expectedErrorPath = '/api/kiosk/upload-photo.php';
        await page.route('**/api/kiosk/upload-photo.php', (route) =>
            route.fulfill({ status: 503, contentType: 'application/json', body: JSON.stringify({ ok: false, message: 'Tạm ngưng upload' }) })
        );
        await page.locator('#next-button').click();
        await page.waitForFunction(() => {
            const badge = document.querySelector('#sync-badge');
            return badge && badge.textContent.includes('tạm dừng');
        }, { timeout: 10000 });
        await page.unroute('**/api/kiosk/upload-photo.php');

        expectedErrorPath = '/api/kiosk/handoff-recovery.php';
        await context.request.get(`${origin}/__test/force-handoff-fail?on=1`);
        await page.locator('#handoff-sync-btn').click();
        await page.waitForFunction(() => {
            const btn = document.querySelector('#handoff-sync-btn');
            return btn && !btn.disabled;
        }, { timeout: 8000 });
        // Must STILL be on Step 6!
        assert.equal(await page.locator('#sync-badge').count(), 1, 'Kiosk must not reset when handoff API fails');

        expectedErrorPath = null;
        await context.request.get(`${origin}/__test/force-handoff-fail?on=0`);
        await page.locator('#handoff-sync-btn').click();
        await page.locator('[data-camera="classic"]').waitFor({ timeout: 8000 });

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

        await mobilePage.locator('#withdraw-consent').click({timeout:5000});
        await mobilePage.getByText(/Đã rút lại đồng ý/).waitFor({timeout:5000});
        await mobilePage.reload();
        await mobilePage.waitForLoadState('networkidle');
        assert.equal(await mobilePage.locator('#withdraw-consent').count(),0);
        assert.equal(await mobilePage.locator('#download-gallery').count(),1);
        // Render the demo gallery with browser-only photos using the same gallery module.
        await mobilePage.evaluate(() => {
            const canvas = document.createElement('canvas');
            sessionStorage.setItem('photorain.gallery', JSON.stringify({
                strip:canvas.toDataURL(), photos:Array(4).fill(canvas.toDataURL('image/jpeg')),
                camera:'Classic', frame:'Strip'
            }));
        });
        await mobilePage.route('**/gallery-demo', route => route.fulfill({
            contentType:'text/html',
            body:'<div id="gallery-content"></div><script type="module" src="/assets/js/gallery.js"></script>'
        }));
        await mobilePage.goto(origin + '/gallery-demo');
        await mobilePage.locator('.gallery-thumbnails img').first().waitFor({timeout:5000});
        const png = mobilePage.waitForEvent('download');
        await mobilePage.getByRole('button', {name:'Tải bộ ảnh PNG'}).click();
        assert.equal((await png).suggestedFilename(),'photo-rain.png');
        const download = mobilePage.waitForEvent('download');
        await mobilePage.locator('.gallery-thumbnails a').first().click();
        assert.equal((await download).suggestedFilename(),'photo-rain-1.jpg');

        // Invalid token Gallery check (zero sample image!)
        await mobilePage.goto(`${origin}/gallery?token=invalid`);
        await mobilePage.getByRole('heading', { name: /không hợp lệ/i }).waitFor();
        assert.equal((await mobilePage.content()).includes('sample-friends.jpg'), false);

        assert.deepEqual(errors, [], 'Zero browser JS errors expected');
        console.log('PASS Phase 4 Playwright E2E: fake webcam, IDB recovery, handoff fail/success guard, dropped-finalize QR recovery, 5/5 QR, 390px mobile Gallery');
    } finally {
        await browser?.close();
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
