const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const { once } = require('node:events');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');

const SECRET = 'TESTVNPAYSECRETKEY1234567890';
const TMN = 'PHOTORAIN';

function signVnpay(params, secret = SECRET) {
    const clean = {};
    for (const key of Object.keys(params).sort()) {
        if (params[key] !== '' && params[key] !== undefined && key !== 'vnp_SecureHash' && key !== 'vnp_SecureHashType') {
            clean[key] = String(params[key]);
        }
    }
    const qs = new URLSearchParams(clean).toString();
    const hash = crypto.createHmac('sha512', secret).update(qs, 'utf8').digest('hex');
    return `${qs}&vnp_SecureHash=${hash}`;
}

async function run() {
    const probe = net.createServer().listen(0, '127.0.0.1');
    await once(probe, 'listening');
    const port = probe.address().port;
    await new Promise((resolve) => probe.close(resolve));

    const origin = `http://127.0.0.1:${port}`;
    const artifacts = path.join(__dirname, 'artifacts');
    fs.mkdirSync(artifacts, { recursive: true });
    const stateFile = path.join(artifacts, `phase3-state-${process.pid}.json`);
    if (fs.existsSync(stateFile)) fs.unlinkSync(stateFile);

    const server = spawn(
        process.env.PHP_BIN || 'php',
        ['-S', `127.0.0.1:${port}`, path.join(__dirname, 'phase3-router.php')],
        { stdio: 'ignore', env: { ...process.env, PHASE3_TEST_STATE: stateFile } }
    );

    const call = async (route, { method = 'GET', body, cookie = '' } = {}) => {
        const headers = {};
        if (cookie) headers.cookie = cookie;
        if (body !== undefined) headers['content-type'] = 'application/json';
        const res = await fetch(origin + route, {
            method,
            headers,
            body: body !== undefined ? JSON.stringify(body) : undefined,
        });
        const setCookie = res.headers.get('set-cookie');
        const text = await res.text();
        return {
            status: res.status,
            cookie: setCookie ? setCookie.split(';')[0] : cookie,
            setCookieRaw: setCookie || '',
            text,
            json: () => JSON.parse(text),
        };
    };

    try {
        // Wait for server.
        for (let i = 0; i < 40; i++) {
            try {
                const r = await call('/api/kiosk/catalog.php');
                if (r.status === 401) break;
            } catch {
                await new Promise((r) => setTimeout(r, 50));
            }
        }

        // 1. Unpaired kiosk blocked.
        assert.equal((await call('/api/kiosk/catalog.php')).status, 401);
        assert.equal((await call('/api/kiosk/orders.php', { method: 'POST', body: { filter_code: 'classic', package_code: 'GRID_4', print_copies: 2 } })).status, 401);

        // 2. Malformed token rejected (400), unknown hex token rejected (401), valid token pairs Kiosk A with HttpOnly cookie.
        assert.equal((await call('/api/kiosk/pair.php', { method: 'POST', body: { token: 'z'.repeat(64) } })).status, 400);
        assert.equal((await call('/api/kiosk/pair.php', { method: 'POST', body: { token: 'c'.repeat(64) } })).status, 401);
        const pairA = await call('/api/kiosk/pair.php', { method: 'POST', body: { token: 'a'.repeat(64) } });
        assert.equal(pairA.status, 200);
        assert.match(pairA.setCookieRaw, /HttpOnly/i);
        const cookieA = pairA.cookie;

        // 3. Catalog returns backend packages.
        const cat = await call('/api/kiosk/catalog.php', { cookie: cookieA });
        assert.equal(cat.status, 200);
        assert.equal(cat.json().packages.length, 2);

        // 4. Create order ignoring client-tampered price (amount_vnd: 1).
        const ordRes = await call('/api/kiosk/orders.php', {
            method: 'POST',
            cookie: cookieA,
            body: { filter_code: 'classic', package_code: 'GRID_4', print_copies: 3, amount_vnd: 1, booth_id: 'booth-b' },
        });
        assert.equal(ordRes.status, 201);
        const order = ordRes.json();
        assert.equal(order.amount_vnd, 120000);
        assert.ok(order.payment_url.includes('sandbox.vnpayment.vn'));

        // 5. Read-only Return URL before IPN must NOT confirm payment.
        const preReturnQs = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: String(order.amount_vnd * 100),
            vnp_TxnRef: order.merchant_reference,
            vnp_TransactionNo: '140001',
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
        });
        const preReturn = await call(`/payment-return.php?${preReturnQs}`);
        assert.equal(preReturn.status, 200);
        assert.match(preReturn.text, /Đang chờ xác nhận máy chủ/);
        const stillPending = (await call(`/api/kiosk/order-status.php?order_code=${order.order_code}`, { cookie: cookieA })).json();
        assert.equal(stillPending.order_status, 'pending_payment');
        assert.equal(stillPending.session, null);

        // 6. Session capture before payment is blocked.
        assert.equal((await call('/api/kiosk/session-state.php', { method: 'POST', cookie: cookieA, body: { session_code: 'SS-FAKE', action: 'start' } })).status, 404);

        // 7. IPN with invalid signature -> RspCode 97.
        const badSigIpn = await call(`/api/payment/vnpay-ipn.php?vnp_TmnCode=${TMN}&vnp_Amount=12000000&vnp_TxnRef=${order.merchant_reference}&vnp_ResponseCode=00&vnp_TransactionStatus=00&vnp_SecureHash=${'0'.repeat(128)}`);
        assert.equal(badSigIpn.json().RspCode, '97');

        // 8. IPN with wrong TMN -> RspCode 97.
        const wrongTmnQs = signVnpay({
            vnp_TmnCode: 'OTHER',
            vnp_Amount: String(order.amount_vnd * 100),
            vnp_TxnRef: order.merchant_reference,
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
        });
        assert.equal((await call(`/api/payment/vnpay-ipn.php?${wrongTmnQs}`)).json().RspCode, '97');

        // 9. IPN failed payment -> RspCode 00, attempt=failed, order still pending.
        const failQs = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: String(order.amount_vnd * 100),
            vnp_TxnRef: order.merchant_reference,
            vnp_TransactionNo: '0',
            vnp_ResponseCode: '24',
            vnp_TransactionStatus: '02',
        });
        assert.equal((await call(`/api/payment/vnpay-ipn.php?${failQs}`)).json().RspCode, '00');
        assert.equal((await call(`/api/kiosk/order-status.php?order_code=${order.order_code}`, { cookie: cookieA })).json().attempt.status, 'failed');

        // 10. Retry payment generates new merchant_reference.
        const retry = (await call('/api/kiosk/retry-payment.php', { method: 'POST', cookie: cookieA, body: { order_code: order.order_code } })).json();
        assert.equal(retry.ok, true);
        assert.notEqual(retry.merchant_reference, order.merchant_reference);

        // 11. Valid IPN success -> RspCode 00 + session issued.
        const okQs = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: String(order.amount_vnd * 100),
            vnp_TxnRef: retry.merchant_reference,
            vnp_TransactionNo: '14999999',
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
            vnp_BankCode: 'NCB',
            vnp_PayDate: '20261211101500',
        });
        assert.equal((await call(`/api/payment/vnpay-ipn.php?${okQs}`)).json().RspCode, '00');

        // 12. Duplicate IPN -> RspCode 02.
        assert.equal((await call(`/api/payment/vnpay-ipn.php?${okQs}`)).json().RspCode, '02');

        // 13. Late failed IPN on paid attempt -> RspCode 02, order stays paid.
        const lateFailQs = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: String(order.amount_vnd * 100),
            vnp_TxnRef: retry.merchant_reference,
            vnp_TransactionNo: '14999999',
            vnp_ResponseCode: '99',
            vnp_TransactionStatus: '02',
        });
        assert.equal((await call(`/api/payment/vnpay-ipn.php?${lateFailQs}`)).json().RspCode, '02');

        // 14. Order status on Kiosk A now shows paid + session.
        const paidStatus = (await call(`/api/kiosk/order-status.php?order_code=${order.order_code}`, { cookie: cookieA })).json();
        assert.equal(paidStatus.order_status, 'paid');
        assert.ok(paidStatus.session.code);

        // 15. Return URL after IPN shows paid.
        const postReturn = await call(`/payment-return.php?${okQs}`);
        assert.match(postReturn.text, /Thanh toán thành công/);

        // 16. Cross-booth isolation: Kiosk B cannot query Kiosk A's order.
        const pairB = await call('/api/kiosk/pair.php', { method: 'POST', body: { token: 'b'.repeat(64) } });
        const cookieB = pairB.cookie;
        assert.equal((await call(`/api/kiosk/order-status.php?order_code=${order.order_code}`, { cookie: cookieB })).status, 404);

        // 17. Kiosk A starts and completes session.
        const startRes = await call('/api/kiosk/session-state.php', { method: 'POST', cookie: cookieA, body: { session_code: paidStatus.session.code, action: 'start' } });
        assert.equal(startRes.status, 200);
        assert.equal(startRes.json().status, 'capturing');
        const doneRes = await call('/api/kiosk/session-state.php', { method: 'POST', cookie: cookieA, body: { session_code: paidStatus.session.code, action: 'complete' } });
        assert.equal(doneRes.status, 200);
        assert.equal(doneRes.json().status, 'completed');

        console.log('PASS Phase 3 HTTP integration: kiosk pairing, server pricing, IPN verification, read-only return, cross-booth isolation, session lifecycle');
    } finally {
        server.kill();
        await once(server, 'close');
        if (fs.existsSync(stateFile)) fs.unlinkSync(stateFile);
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
