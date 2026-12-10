const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const { once } = require('node:events');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');

const SECRET = 'TESTVNPAYSECRETKEY1234567890';
const TMN = 'PHOTORAIN';
const VALID_PNG = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAADklEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    'base64'
);
// Distinct valid 1x1 PNG with different SHA-256 for overwrite/recovery mismatch tests.
const ALT_PNG = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    'base64'
);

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
    const stateFile = path.join(artifacts, `phase4-http-state-${process.pid}.json`);
    const storageDir = path.join(artifacts, `phase4-http-storage-${process.pid}`);
    fs.rmSync(stateFile, { force: true });
    fs.rmSync(storageDir, { recursive: true, force: true });

    const server = spawn(
        process.env.PHP_BIN || 'php',
        ['-S', `127.0.0.1:${port}`, path.join(__dirname, 'phase4-router.php')],
        { stdio: 'ignore', env: { ...process.env, PHASE4_TEST_STATE: stateFile, PHASE4_STORAGE_DIR: storageDir } }
    );

    const call = async (route, { method = 'GET', body, formData, cookie = '' } = {}) => {
        const headers = {};
        if (cookie) headers.cookie = cookie;
        let payload = body;
        if (formData) {
            payload = formData;
        } else if (body !== undefined) {
            headers['content-type'] = 'application/json';
            payload = JSON.stringify(body);
        }
        const res = await fetch(origin + route, { method, headers, body: payload, redirect: 'manual' });
        const setCookie = res.headers.get('set-cookie');
        const text = await res.text();
        return {
            status: res.status,
            headers: res.headers,
            cookie: setCookie ? setCookie.split(';')[0] : cookie,
            text,
            json: () => JSON.parse(text),
        };
    };

    try {
        for (let i = 0; i < 40; i++) {
            try {
                const r = await call('/api/kiosk/catalog.php');
                if (r.status === 401) break;
            } catch {
                await new Promise((r) => setTimeout(r, 50));
            }
        }

        // Pair Kiosk A & Kiosk B
        const cookieA = (await call('/api/kiosk/pair.php', { method: 'POST', body: { token: 'a'.repeat(64) } })).cookie;
        const cookieB = (await call('/api/kiosk/pair.php', { method: 'POST', body: { token: 'b'.repeat(64) } })).cookie;

        // 1. Standard 5/5 order on Kiosk A
        const ordA = (await call('/api/kiosk/orders.php', {
            method: 'POST',
            cookie: cookieA,
            body: { filter_code: 'classic', package_code: 'STRIP_4', print_copies: 2 },
        })).json();
        const ipnA = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: '7000000',
            vnp_TxnRef: ordA.merchant_reference,
            vnp_TransactionNo: '141001',
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
        });
        const ipnResA = (await call(`/api/payment/vnpay-ipn.php?${ipnA}`)).json();
        assert.equal(ipnResA.RspCode, '00');
        const stA = (await call(`/api/kiosk/order-status.php?order_code=${ordA.order_code}`, { cookie: cookieA })).json();
        const sessA = stA.session.code;

        if (process.env.PHASE8_LOAD === '1') {
            const durations = [];
            const start = performance.now();
            const poll = async () => {
                for (let i = 0; i < 10; i++) {
                    const sent = performance.now();
                    const res = await call(`/api/kiosk/order-status.php?order_code=${ordA.order_code}`, { cookie: cookieA });
                    assert.equal(res.status, 200);
                    assert.equal(res.json().session.code, sessA);
                    durations.push(performance.now() - sent);
                }
            };
            await Promise.all(Array.from({ length: 8 }, poll));
            const elapsed = performance.now() - start;
            durations.sort((a, b) => a - b);
            const p95 = durations[Math.ceil(0.95 * durations.length) - 1];
            console.log(`Order status: 8 clients, ${durations.length} requests, p95 ${p95.toFixed(1)} ms, ${(1000 * durations.length / elapsed).toFixed(1)} req/s`);
        }

        // Invalid binary image rejected (422)
        const badForm = new FormData();
        badForm.append('session_code', sessA);
        badForm.append('slot', 'shot_1');
        badForm.append('file', new Blob(['not an image at all ' + 'x'.repeat(80)], { type: 'image/png' }), 'bad.png');
        assert.equal((await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieA, formData: badForm })).status, 422);

        // Cross-kiosk upload rejected (404)
        const crossForm = new FormData();
        crossForm.append('session_code', sessA);
        crossForm.append('slot', 'shot_1');
        crossForm.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'shot_1.png');
        assert.equal((await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieB, formData: crossForm })).status, 404);

        // Upload all 5 slots on Kiosk A
        for (const slot of ['shot_1', 'shot_2', 'shot_3', 'shot_4', 'final']) {
            const fd = new FormData();
            fd.append('session_code', sessA);
            fd.append('slot', slot);
            fd.append('file', new Blob([VALID_PNG], { type: 'image/png' }), `${slot}.png`);
            const up = await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieA, formData: fd });
            assert.equal(up.status, 200, `Upload ${slot} failed: ${up.status} ${up.text}`);
        }

        // Lost-response retry on 'final' converges without duplicate
        const retryFd = new FormData();
        retryFd.append('session_code', sessA);
        retryFd.append('slot', 'final');
        retryFd.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'final.png');
        const retryUp = await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieA, formData: retryFd });
        assert.equal(retryUp.status, 200);
        assert.equal(retryUp.json().stored_files, 5);

        // Finalize with dropped HTTP response simulation -> server committed link 1 but client missed it!
        // Retrying with recover_lost_qr=true revokes unreceived link 1 and returns a fresh working gallery_url.
        await call('/__test/drop-next-finalize?on=1');
        const droppedFin = await call('/api/kiosk/finalize-session.php', {
            method: 'POST',
            cookie: cookieA,
            body: { session_code: sessA, frame_color: '#f2d8df', caption: 'Phase 4', queue_print: true },
        });
        assert.equal(droppedFin.status, 503);

        const finA = (await call('/api/kiosk/finalize-session.php', {
            method: 'POST',
            cookie: cookieA,
            body: { session_code: sessA, frame_color: '#f2d8df', caption: 'Phase 4', queue_print: true, recover_lost_qr: true },
        })).json();
        assert.equal(finA.complete, true);
        assert.equal(finA.link_recovered, true);
        assert.ok(finA.gallery_url.startsWith(`${origin}/gallery.php?token=`));
        const tokenA = new URL(finA.gallery_url).searchParams.get('token');

        // Stored overwrite guard: uploading different ALT_PNG to already-stored shot_3 returns 409 slot_already_stored!
        const owFd = new FormData();
        owFd.append('session_code', sessA);
        owFd.append('slot', 'shot_3');
        owFd.append('file', new Blob([ALT_PNG], { type: 'image/png' }), 'shot_3.png');
        const owRes = await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieA, formData: owFd });
        assert.equal(owRes.status, 409);
        assert.equal(owRes.json().error, 'slot_already_stored');

        // Verify original Storage bytes of shot_3 were untouched.
        const origDl = await call(`/api/gallery/download.php?token=${tokenA}&slot=shot_3&format=json`);
        assert.equal(origDl.status, 200);
        const origStoredUrl = new URL(origDl.json().url);
        const origBytes = Buffer.from(await (await fetch(origStoredUrl)).arrayBuffer());
        assert.equal(Buffer.compare(origBytes, VALID_PNG), 0);

        // 1-byte tamper on Storage keeping identical size & MIME -> Gallery detects checksum mismatch!
        await call(`/__test/corrupt-object?path=${encodeURIComponent(finA.collection_id + '/2')}&mode=bytes`);
        const corruptGal = await call(`/gallery.php?token=${tokenA}`);
        assert.match(corruptGal.text, /"state":"missing_storage"/);

        // Restore shot_2 with wrong PNG -> 409 slot_checksum_mismatch; then with original VALID_PNG -> 200 & Gallery ready!
        const mismatchFd = new FormData();
        mismatchFd.append('session_code', sessA);
        mismatchFd.append('slot', 'shot_2');
        mismatchFd.append('file', new Blob([ALT_PNG], { type: 'image/png' }), 'shot_2.png');
        const misRes = await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieA, formData: mismatchFd });
        assert.equal(misRes.status, 409);
        assert.equal(misRes.json().error, 'slot_checksum_mismatch');

        const fixFd = new FormData();
        fixFd.append('session_code', sessA);
        fixFd.append('slot', 'shot_2');
        fixFd.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'shot_2.png');
        assert.equal((await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieA, formData: fixFd })).status, 200);

        // Gallery ready renders JSON state=ready with 5 files, NO sample-friends.jpg!
        const galPage = await call(`/gallery.php?token=${tokenA}`);
        assert.equal(galPage.status, 200);
        assert.match(galPage.text, /"state":"ready"/);
        assert.match(galPage.text, /"required_files":5/);
        assert.equal(galPage.text.includes('sample-friends.jpg'), false);

        // Download endpoint returns 302 Signed URL
        const dlRes = await call(`/api/gallery/download.php?token=${tokenA}&slot=shot_2`);
        assert.equal(dlRes.status, 302);
        assert.ok(dlRes.headers.get('location').includes('__mock/storage-object'));

        // Simulate missing object on Storage -> Gallery detects and marks 'missing' instead of serving broken/sample!
        await call(`/__test/delete-object?path=${encodeURIComponent(finA.collection_id + '/3')}`);
        const missingPage = await call(`/gallery.php?token=${tokenA}`);
        assert.match(missingPage.text, /"state":"missing_storage"/);
        assert.equal(missingPage.text.includes('sample-friends.jpg'), false);
        assert.equal((await call(`/api/gallery/download.php?token=${tokenA}&slot=shot_3`)).status, 409);

        // 2. Final-only 1/1 package on Kiosk B: shot_1 upload & download denied!
        const ordB = (await call('/api/kiosk/orders.php', {
            method: 'POST',
            cookie: cookieB,
            body: { filter_code: 'classic', package_code: 'FINAL_ONLY', print_copies: 2 },
        })).json();
        const ipnB = signVnpay({
            vnp_TmnCode: TMN,
            vnp_Amount: '6000000',
            vnp_TxnRef: ordB.merchant_reference,
            vnp_TransactionNo: '141002',
            vnp_ResponseCode: '00',
            vnp_TransactionStatus: '00',
        });
        assert.equal((await call(`/api/payment/vnpay-ipn.php?${ipnB}`)).json().RspCode, '00');
        const sessB = (await call(`/api/kiosk/order-status.php?order_code=${ordB.order_code}`, { cookie: cookieB })).json().session.code;
        const fdBShot = new FormData();
        fdBShot.append('session_code', sessB);
        fdBShot.append('slot', 'shot_1');
        fdBShot.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'shot_1.png');
        assert.equal((await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieB, formData: fdBShot })).status, 403);

        const fdBFinal = new FormData();
        fdBFinal.append('session_code', sessB);
        fdBFinal.append('slot', 'final');
        fdBFinal.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'final.png');
        assert.equal((await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieB, formData: fdBFinal })).status, 200);
        const finB = (await call('/api/kiosk/finalize-session.php', {
            method: 'POST',
            cookie: cookieB,
            body: { session_code: sessB, frame_color: '#ffffff', caption: '', queue_print: true },
        })).json();
        const tokenB = new URL(finB.gallery_url).searchParams.get('token');
        const galB = await call(`/gallery.php?token=${tokenB}`);
        assert.match(galB.text, /"state":"ready"/);
        assert.match(galB.text, /"required_files":1/);
        assert.equal((await call(`/api/gallery/download.php?token=${tokenB}&slot=shot_1`)).status, 403);

        // Invalid token gallery shows error without sample image
        const badGal = await call(`/gallery.php?token=${'f'.repeat(64)}`);
        assert.match(badGal.text, /"state":"invalid"/);
        assert.equal(badGal.text.includes('sample-friends.jpg'), false);

        // Expire & clean collection B and verify upload, finalize, handoff reject (410 collection_expired) & Gallery is expired (410)
        await call(`/__test/clean-collection?id=${encodeURIComponent(finB.collection_id)}`);
        const expGal = await call(`/gallery.php?token=${tokenB}`);
        assert.match(expGal.text, /"state":"expired"/);
        assert.equal((await call(`/api/gallery/download.php?token=${tokenB}&slot=final`)).status, 410);

        const expUpFd = new FormData();
        expUpFd.append('session_code', sessB);
        expUpFd.append('slot', 'final');
        expUpFd.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'final.png');
        const expUp = await call('/api/kiosk/upload-photo.php', { method: 'POST', cookie: cookieB, formData: expUpFd });
        assert.equal(expUp.status, 410);
        assert.equal(expUp.json().error, 'collection_expired');

        const expFin = await call('/api/kiosk/finalize-session.php', {
            method: 'POST',
            cookie: cookieB,
            body: { session_code: sessB, frame_color: '#ffffff', caption: '' },
        });
        assert.equal(expFin.status, 410);

        const expHandoff = await call('/api/kiosk/handoff-recovery.php', {
            method: 'POST',
            cookie: cookieB,
            body: { session_code: sessB, issue: 'awaiting_kiosk' },
        });
        assert.equal(expHandoff.status, 410);

        console.log('PASS Phase 4 HTTP integration: Storage integrity/checksum, overwrite protection, lost-finalize QR recovery, expiry guard, 5/5 & 1/1, Gallery & isolation');
    } finally {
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
