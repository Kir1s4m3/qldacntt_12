// HTTP integration tests for Phase 5 operations, parallel concurrency (2 PHP workers sharing flock + atomic Storage),
// Media Library private bucket isolation, RBAC & locked-account enforcement.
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
const ALT_PNG = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    'base64'
);

async function getFreePort() {
    const probe = net.createServer().listen(0, '127.0.0.1');
    await once(probe, 'listening');
    const port = probe.address().port;
    await new Promise((r) => probe.close(r));
    return port;
}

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
    const port1 = await getFreePort();
    const port2 = await getFreePort();
    const origin1 = `http://127.0.0.1:${port1}`;
    const origin2 = `http://127.0.0.1:${port2}`;

    const artifacts = path.join(__dirname, 'artifacts');
    fs.mkdirSync(artifacts, { recursive: true });
    const stateFile = path.join(artifacts, `phase5-http-state-${process.pid}.json`);
    const photoDir = path.join(artifacts, `phase5-http-photo-${process.pid}`);
    const mediaDir = path.join(artifacts, `phase5-http-media-${process.pid}`);
    const sessDir = fs.mkdtempSync(path.join(artifacts, 'phase5-http-sess-'));

    const env = { ...process.env, PHASE5_TEST_STATE: stateFile, PHASE5_PHOTO_DIR: photoDir, PHASE5_MEDIA_DIR: mediaDir };
    const phpBin = process.env.PHP_BIN || 'php';
    const srv1 = spawn(phpBin, ['-d', `session.save_path=${sessDir}`, '-S', `127.0.0.1:${port1}`, path.join(__dirname, 'phase5-router.php')], { stdio: 'ignore', env });
    const srv2 = spawn(phpBin, ['-d', `session.save_path=${sessDir}`, '-S', `127.0.0.1:${port2}`, path.join(__dirname, 'phase5-router.php')], { stdio: 'ignore', env });

    const call = async (base, route, { method = 'GET', form, formData, jsonBody, cookie = '' } = {}) => {
        const headers = {};
        if (cookie) headers.cookie = cookie;
        let body;
        if (formData) {
            body = formData;
        } else if (form) {
            body = new URLSearchParams(form);
        } else if (jsonBody !== undefined) {
            headers['content-type'] = 'application/json';
            body = JSON.stringify(jsonBody);
        }
        const res = await fetch(base + route, { method, headers, body, redirect: 'manual' });
        const sc = res.headers.get('set-cookie');
        const text = await res.text();
        return { status: res.status, headers: res.headers, cookie: sc ? sc.split(';')[0] : cookie, text, json: () => JSON.parse(text) };
    };

    const getCsrf = (html) => {
        const m = html.match(/name="csrf" value="([^"]+)"/);
        if (!m) throw new Error('Missing CSRF in HTML');
        return m[1];
    };

    const loginAs = async (base, route, email) => {
        const init = await call(base, route);
        const loginRes = await call(base, route, { method: 'POST', cookie: init.cookie, form: { csrf: getCsrf(init.text), action: 'login', email, password: 'x' } });
        assert.equal(loginRes.status, 303);
        const page = await call(base, route, { cookie: loginRes.cookie });
        return { cookie: loginRes.cookie, csrf: getCsrf(page.text), html: page.text };
    };

    try {
        for (let i = 0; i < 40; i++) {
            try {
                if ((await call(origin1, '/admin.php')).status === 200 && (await call(origin2, '/admin.php')).status === 200) break;
            } catch {
                await new Promise((r) => setTimeout(r, 50));
            }
        }

        const branchA = '00000000-0000-4000-8000-000000000010';
        const branchB = '00000000-0000-4000-8000-000000000011';
        const boothA = '00000000-0000-4000-8000-000000000020';
        const itemPaper = '00000000-0000-4000-8000-000000000030';

        // 1. Concurrent Stock Withdrawal Test across 2 parallel PHP workers (starting stock = 10, 2 requests try -7 simultaneously!)
        const owner1 = await loginAs(origin1, '/admin.php', 'owner5@example.invalid');
        const owner2 = await loginAs(origin2, '/admin.php', 'owner5@example.invalid');
        const [mv1, mv2] = await Promise.all([
            call(origin1, '/admin.php', {
                method: 'POST', cookie: owner1.cookie,
                form: { csrf: owner1.csrf, branch: branchA, page: 'inventory', action: 'record_stock_movement', item_id: itemPaper, reason: 'usage', direction: 'out', quantity: '7', note: 'Parallel A' },
            }),
            call(origin2, '/admin.php', {
                method: 'POST', cookie: owner2.cookie,
                form: { csrf: owner2.csrf, branch: branchA, page: 'inventory', action: 'record_stock_movement', item_id: itemPaper, reason: 'usage', direction: 'out', quantity: '7', note: 'Parallel B' },
            }),
        ]);
        const outcomes = [mv1.text, mv2.text];
        const okCount = outcomes.filter((t) => t.includes('Đã ghi nhận biến động kho')).length;
        const failCount = outcomes.filter((t) => t.includes('Không đủ số lượng tồn kho')).length;
        assert.equal(okCount, 1, 'Exactly one parallel withdrawal of 7 from 10 must succeed');
        assert.equal(failCount, 1, 'Second parallel withdrawal must be blocked cleanly');

        // 2. Concurrent Phase 4 Upload Race Test (`x-upsert: false` + pending_sha256 claim across 2 parallel workers)
        const kCookie1 = (await call(origin1, '/api/kiosk/pair.php', { method: 'POST', jsonBody: { token: 'a'.repeat(64) } })).cookie;
        const kCookie2 = (await call(origin2, '/api/kiosk/pair.php', { method: 'POST', jsonBody: { token: 'a'.repeat(64) } })).cookie;
        const ord = (await call(origin1, '/api/kiosk/orders.php', {
            method: 'POST', cookie: kCookie1,
            jsonBody: { filter_code: 'classic', package_code: 'STRIP_4', print_copies: 2 },
        })).json();
        const ipnQs = signVnpay({ vnp_TmnCode: TMN, vnp_Amount: '7000000', vnp_TxnRef: ord.merchant_reference, vnp_TransactionNo: '150001', vnp_ResponseCode: '00', vnp_TransactionStatus: '00' });
        assert.equal((await call(origin1, `/api/payment/vnpay-ipn.php?${ipnQs}`)).json().RspCode, '00');
        const sessCode = (await call(origin1, `/api/kiosk/order-status.php?order_code=${ord.order_code}`, { cookie: kCookie1 })).json().session.code;

        const fdA = new FormData();
        fdA.append('session_code', sessCode);
        fdA.append('slot', 'shot_1');
        fdA.append('file', new Blob([VALID_PNG], { type: 'image/png' }), 'a.png');

        const fdB = new FormData();
        fdB.append('session_code', sessCode);
        fdB.append('slot', 'shot_1');
        fdB.append('file', new Blob([ALT_PNG], { type: 'image/png' }), 'b.png');

        const [upA, upB] = await Promise.all([
            call(origin1, '/api/kiosk/upload-photo.php', { method: 'POST', cookie: kCookie1, formData: fdA }),
            call(origin2, '/api/kiosk/upload-photo.php', { method: 'POST', cookie: kCookie2, formData: fdB }),
        ]);
        const upStatuses = [upA.status, upB.status].sort();
        assert.deepEqual(upStatuses, [200, 409], 'Concurrent different-content upload to same pending slot must allow 1 and reject conflict (409)');

        // 3. UC04 Incident lifecycle over HTTP & Staff/Technician RBAC
        const staff = await loginAs(origin1, '/staff.php', 'staff5@example.invalid');
        const tech = await loginAs(origin1, '/staff.php', 'tech5@example.invalid');

        // Staff opens incident on K02
        const incOpenRes = await call(origin1, '/staff.php', {
            method: 'POST', cookie: staff.cookie,
            form: { csrf: staff.csrf, branch: branchA, page: 'incidents', action: 'open_incident', booth_id: boothA, severity: 'high', summary: 'Mất kết nối máy in K02', pause_booth: '1' },
        });
        assert.match(incOpenRes.text, /Đã mở phiếu báo sự cố/);

        // Maintenance booth rejects new Kiosk order with 409
        const blockedOrd = await call(origin1, '/api/kiosk/orders.php', {
            method: 'POST', cookie: kCookie1,
            jsonBody: { filter_code: 'classic', package_code: 'STRIP_4', print_copies: 2 },
        });
        assert.equal(blockedOrd.status, 409);

        // Staff CANNOT claim incident (403)
        const incPage = await call(origin1, '/staff.php?page=incidents&branch=' + branchA, { cookie: tech.cookie });
        const incId = incPage.text.match(/name="incident_id" value="([^"]+)"/)[1];
        assert.equal((await call(origin1, '/staff.php', { method: 'POST', cookie: staff.cookie, form: { csrf: staff.csrf, branch: branchA, page: 'incidents', action: 'claim_incident', incident_id: incId } })).status, 403);

        // Technician claims & resolves -> brings booth back to ready!
        await call(origin1, '/staff.php', { method: 'POST', cookie: tech.cookie, form: { csrf: tech.csrf, branch: branchA, page: 'incidents', action: 'claim_incident', incident_id: incId, note: 'Nhận ca xử lý' } });
        const resRes = await call(origin1, '/staff.php', { method: 'POST', cookie: tech.cookie, form: { csrf: tech.csrf, branch: branchA, page: 'incidents', action: 'resolve_incident', incident_id: incId, resolution_note: 'Cắm lại cáp USB và test in OK', paper_remaining: '95', ink_remaining_percent: '80', return_booth_ready: '1' } });
        assert.match(resRes.text, /Đã đóng phiếu sự cố/);

        // 4. Media Library upload/download + RBAC isolation + Locked account test
        const media = await loginAs(origin1, '/staff.php', 'media5@example.invalid');
        // Media blocked from customer photos & inventory
        assert.equal((await call(origin1, `/staff.php?branch=${branchA}&page=photos`, { cookie: media.cookie })).status, 403);
        assert.equal((await call(origin1, `/staff.php?branch=${branchA}&page=inventory`, { cookie: media.cookie })).status, 403);
        // Technician blocked from media library
        assert.equal((await call(origin1, `/staff.php?branch=${branchA}&page=media`, { cookie: tech.cookie })).status, 403);
        // Cross-branch owner blocked
        assert.equal((await call(origin1, `/admin.php?branch=${branchB}&page=media`, { cookie: owner1.cookie })).status, 403);

        // Media uploads PNG to media-library
        const mFd = new FormData();
        mFd.append('csrf', media.csrf);
        mFd.append('branch', branchA);
        mFd.append('page', 'media');
        mFd.append('action', 'upload_media_asset');
        mFd.append('name', 'Spring Border');
        mFd.append('asset_kind', 'frame');
        mFd.append('description', 'Viền mùa xuân');
        mFd.append('media_file', new Blob([VALID_PNG], { type: 'image/png' }), 'spring.png');
        const upMedia = await call(origin1, '/staff.php', { method: 'POST', cookie: media.cookie, formData: mFd });
        assert.match(upMedia.text, /Đã tải lên tư liệu vào kho private media-library/);

        const assetIdMatch = upMedia.text.match(/asset_id=([0-9a-f-]{36})/);
        assert.ok(assetIdMatch);
        const assetId = assetIdMatch[1];

        // Media downloads via /api/media/download.php -> 200 JSON signed URL; Technician denied 403!
        const dlMedia = await call(origin1, `/api/media/download.php?branch=${branchA}&asset_id=${assetId}&format=json`, { cookie: media.cookie });
        assert.equal(dlMedia.status, 200);
        assert.ok(dlMedia.json().url.includes('__mock/media-object'));
        assert.equal((await call(origin1, `/api/media/download.php?branch=${branchA}&asset_id=${assetId}&format=json`, { cookie: tech.cookie })).status, 403);

        // Lock media user mid-session -> immediate 403 on both /staff.php and /api/media/download.php!
        await call(origin1, '/__test/lock-user?email=media5@example.invalid&locked=1');
        assert.equal((await call(origin1, `/staff.php?branch=${branchA}&page=media`, { cookie: media.cookie })).status, 403);
        assert.equal((await call(origin1, `/api/media/download.php?branch=${branchA}&asset_id=${assetId}&format=json`, { cookie: media.cookie })).status, 403);

        console.log('PASS Phase 5 HTTP integration: parallel stock lock, Phase 4 concurrent upload conflict guard, UC04, private media-library, RBAC & locked user');
    } finally {
        srv1.kill();
        srv2.kill();
        await Promise.all([once(srv1, 'close'), once(srv2, 'close')]);
        fs.rmSync(stateFile, { force: true });
        fs.rmSync(stateFile + '.lock', { force: true });
        fs.rmSync(photoDir, { recursive: true, force: true });
        fs.rmSync(mediaDir, { recursive: true, force: true });
        fs.rmSync(sessDir, { recursive: true, force: true });
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
