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
    const stateFile = path.join(artifacts, `phase3-ux-${process.pid}.json`);
    if (fs.existsSync(stateFile)) fs.unlinkSync(stateFile);

    const server = spawn(
        process.env.PHP_BIN || 'C:\\xampp\\php\\php.exe',
        ['-S', `127.0.0.1:${port}`, path.join(__dirname, 'phase3-router.php')],
        { stdio: 'ignore', env: { ...process.env, PHASE3_TEST_STATE: stateFile } }
    );

    let browser;
    try {
        browser = await chromium.launch({
            headless: true,
            channel: process.env.BROWSER_CHANNEL || 'msedge',
        });
        for (let i = 0; i < 40; i++) {
            try {
                const res = await fetch(`${origin}/index.php`);
                if (res.status === 200) break;
            } catch {
                await new Promise((r) => setTimeout(r, 50));
            }
        }

        const context = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
        // Pair Kiosk A cookie in browser context.
        const pairRes = await context.request.post(`${origin}/api/kiosk/pair.php`, {
            data: { token: 'a'.repeat(64) },
        });
        assert.equal(pairRes.status(), 200);

        const runPaymentFlow = async (mode) => {
            const page = await context.newPage();
            let popups = 0;
            page.on('popup', () => { popups += 1; });

            await page.goto(`${origin}/index.php`);
            await page.locator('[data-camera="classic"]').waitFor();
            await page.locator('#next-button').click();
            await page.locator('[data-frame="grid"]').click();
            assert.equal(await page.locator('[data-frame="grid"]').getAttribute('aria-pressed'), 'true');
            await page.getByRole('button', { name: 'Tiếp tục', exact: true }).click();
            await page.locator('[data-layout="standard"]').click();
            await page.locator('#next-button').click();
            const cover = page.locator('[data-template="landscape"]');
            assert.equal(await cover.getAttribute('aria-label'), '1 ảnh lớn + 4 ảnh nhỏ');
            assert.equal(await page.locator('.frame-template strong').count(), 0);
            await cover.click();
            assert.deepEqual(await cover.locator('canvas').evaluate(canvas => {
                const ctx = canvas.getContext('2d');
                return [[60,60], [60,760], [650,60], [1100,60], [650,760], [1100,760]]
                    .map(([x,y]) => ctx.getImageData(x,y,1,1).data[0]);
            }), [202,202,82,64,217,144]);
            await page.locator('#back-button').click();
            await page.locator('[data-layout="mosaic"]').click();
            await page.locator('#next-button').click();
            assert.equal(await page.locator('[data-template]').count(), 2);
            assert.equal(await cover.count(), 0);
            assert.equal(await page.locator('.template-pager span').innerText(), '1 / 2');
            assert.match(await page.locator('.selection-tip').innerText(), /Các ô cùng số/);
            await page.getByRole('button', { name: 'Mẫu trước' }).click();
            assert.equal(await page.locator('[data-template="classic"]').getAttribute('aria-pressed'), 'true');
            await page.getByRole('button', { name: 'Mẫu sau' }).click();
            assert.equal(await page.locator('[data-template="stars"]').getAttribute('aria-pressed'), 'true');
            await page.locator('#back-button').click();
            assert.equal(await page.locator('[data-layout="mosaic"]').getAttribute('aria-pressed'), 'true');
            await page.locator('#next-button').click();
            assert.equal(await page.locator('[data-template="stars"]').getAttribute('aria-pressed'), 'true');
            await page.locator('#next-button').click();
            await page.locator('#next-button').click();

            await page.locator('#payment-qr svg').waitFor();
            assert.equal(popups, 0, 'Kiosk must not auto-open a new tab');

            const orderCode = (await page.locator('.eyebrow').nth(1).innerText()).replace('ĐƠN DỊCH VỤ ', '').trim();
            const statusBefore = await (await context.request.get(`${origin}/api/kiosk/order-status.php?order_code=${orderCode}`)).json();
            const merchantRef = statusBefore.attempt.merchant_reference;

            if (mode === 'review') {
                await page.route('**/api/kiosk/order-status.php?*', route => route.fulfill({
                    json:{ok:true,order_status:'paid',session:null,reconciliation_required:true}
                }));
                await page.locator('#check-payment').click();
                await page.locator('#finish-review').waitFor({timeout:4000});
                const text=await page.locator('body').innerText();
                assert.ok(text.includes(orderCode) && text.includes(merchantRef));
                assert.match(text,/không thanh toán lại/);
                assert.equal(await page.locator('#payment-qr,#retry-payment,#start-capture-now').count(),0);
                assert.ok(await page.locator('#back-button').isDisabled());
                await page.close();
                return;
            }
            let statusPollsAfterPaid = 0;
            page.on('request', (req) => {
                if (req.url().includes('/api/kiosk/order-status.php') && statusPollsAfterPaid >= 0) {
                    // Tracked after IPN below
                }
            });

            // Trigger VNPay IPN success.
            const ipnQs = signVnpay({
                vnp_TmnCode: TMN,
                vnp_Amount: String(statusBefore.amount_vnd * 100),
                vnp_TxnRef: merchantRef,
                vnp_TransactionNo: '14990001',
                vnp_ResponseCode: '00',
                vnp_TransactionStatus: '00',
                vnp_BankCode: 'NCB',
                vnp_PayDate: '20261211110000',
            });
            const ipnRes = await context.request.get(`${origin}/api/payment/vnpay-ipn.php?${ipnQs}`);
            assert.equal((await ipnRes.json()).RspCode, '00');

            // Verify QR is replaced by payment success screen (with amount, no countdown text, and button).
            await page.locator('#start-capture-now').waitFor({ timeout: 8000 });
            assert.equal(await page.locator('#payment-qr').count(), 0);
            assert.equal(await page.locator('#payment-countdown').count(), 0);
            assert.match(await page.locator('.payment-panel').innerText(), /100\.000/);

            // Monitor that polling stopped once paid.
            let extraPolls = 0;
            page.on('request', (req) => {
                if (req.url().includes('/api/kiosk/order-status.php')) extraPolls += 1;
            });

            if (mode === 'click') {
                await page.locator('#start-capture-now').click();
                await page.locator('#start-capture').waitFor({ timeout: 2000 });
                // Wait past 5s to ensure auto-advance timer was cancelled and doesn't re-trigger.
                await page.waitForTimeout(5500);
            } else {
                await page.locator('#start-capture').waitFor({ timeout: 7500 });
            }

            assert.equal(extraPolls, 0, 'Polling must stop immediately once paid');
            assert.equal(popups, 0, 'No popup tabs allowed');
            await page.close();
        };

        await runPaymentFlow('click');
        await runPaymentFlow('auto');
        await runPaymentFlow('review');
        console.log('PASS Phase 3 Kiosk post-payment UX: no popup, QR replaced on paid, amount shown, no visible counter, button click & 5s auto-advance, timers stopped');
    } finally {
        await browser?.close();
        server.kill();
        await once(server, 'close');
        if (fs.existsSync(stateFile)) fs.unlinkSync(stateFile);
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
