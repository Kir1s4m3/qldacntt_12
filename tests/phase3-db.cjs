// Isolated PostgreSQL instance verifying Phase 3 migration, kiosk isolation, VNPay IPN atomicity, and Phase 2 RBAC preservation.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');

const sha256 = (val) => crypto.createHash('sha256').update(val).digest('hex');

async function run() {
    const db = new PGlite();
    const readSql = (rel) => fs.readFileSync(path.join(__dirname, '../database', rel), 'utf8');
    const one = async (sql, params = []) => (await db.query(sql, params)).rows[0];
    const all = async (sql, params = []) => (await db.query(sql, params)).rows;

    try {
        // 1. Setup synthetic Supabase roles + auth + storage fixtures, then apply Phase 1/2 + Phase 3 migration.
        await db.exec(`
            create role anon;
            create role authenticated;
            create role service_role;
            create schema auth;
            create table auth.users (id uuid primary key, email text unique);
            create function auth.uid() returns uuid language sql as
            'select current_setting(''request.jwt.claim.sub'', true)::uuid';
            grant usage on schema auth to authenticated, service_role;
            create schema storage;
            create table storage.buckets (id text primary key, name text, public boolean);
            create table storage.objects (bucket_id text);
            alter table storage.objects enable row level security;
            grant usage on schema storage to anon, authenticated;
            grant select, insert on storage.objects to anon, authenticated;
            create policy broad_fixture on storage.objects for all using (true) with check (true);
        `);
        await db.exec(readSql('schema.sql'));
        await db.exec(readSql('rls.sql'));
        await db.exec(readSql('seed.sql'));
        await db.exec(readSql('migrations/001_phase3_services_payments.sql'));

        // Seed second booth K03 in DEMO branch + users (owner & staff).
        const ownerId = '00000000-0000-4000-8000-000000000010';
        const staffId = '00000000-0000-4000-8000-000000000011';
        await db.exec(`
            insert into auth.users values ('${ownerId}', 'owner@example.invalid'), ('${staffId}', 'staff@example.invalid');
            insert into branch_memberships (user_id, branch_id, role)
            select '${ownerId}'::uuid, id, 'owner' from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role)
            select '${staffId}'::uuid, id, 'staff' from branches where code = 'DEMO';
            insert into booths (branch_id, code, display_name)
            select id, 'K03', 'Máy chụp K03' from branches where code = 'DEMO';
        `);

        const branchRow = await one("select id from branches where code='DEMO'");
        const boothA = await one("select id from booths where code='K02'");
        const boothB = await one("select id from booths where code='K03'");

        // 2. Verify authenticated RBAC on new Phase 3 Admin RPCs & tables.
        const tokenARaw = 'a'.repeat(64);
        const tokenAHash = sha256(tokenARaw);
        const tokenBRaw = 'b'.repeat(64);
        const tokenBHash = sha256(tokenBRaw);

        // Staff cannot issue kiosk token or update package price or set booth status.
        await db.exec(`set role authenticated; set request.jwt.claim.sub='${staffId}'`);
        await assert.rejects(
            db.query('select issue_kiosk_token($1,$2,$3,$4)', [branchRow.id, boothA.id, tokenAHash, 'Kiosk A']),
            { code: '42501' }
        );
        await assert.rejects(
            db.query('select set_booth_operational_status($1,$2,$3)', [branchRow.id, boothA.id, 'maintenance']),
            { code: '42501' }
        );
        await assert.rejects(
            db.query('select upsert_package_price($1,$2,$3,$4,$5)', [branchRow.id, 'STRIP_4', 80000, 20000, true]),
            { code: '42501' }
        );
        await assert.rejects(db.query('select * from kiosk_tokens'), { code: '42501' });
        await assert.rejects(
            db.query('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7)', [tokenAHash, 'classic', 'STRIP_4', 2, 'O1', 'M1', 15]),
            { code: '42501' }
        );
        await assert.rejects(
            db.query('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8)', ['M1', '1', 70000, 'TMN', '00', '00', 'NCB', '20261211100000']),
            { code: '42501' }
        );

        // Anon cannot call service-role RPCs or read operational tables.
        await db.exec('reset role; set role anon');
        await assert.rejects(db.query('select kiosk_get_catalog($1)', [tokenAHash]), { code: '42501' });
        await assert.rejects(db.query('select * from service_orders'), { code: '42501' });

        // Owner issues tokens for K02 and K03.
        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select issue_kiosk_token($1,$2,$3,$4)', [branchRow.id, boothA.id, tokenAHash, 'K02']);
        await db.query('select issue_kiosk_token($1,$2,$3,$4)', [branchRow.id, boothB.id, tokenBHash, 'K03']);
        const kiosksList = await all('select * from branch_kiosks($1)', [branchRow.id]);
        assert.equal(kiosksList.length, 2);
        assert.equal(kiosksList[0].has_active_token, true);

        // 3. Switch to service_role and verify catalog & booth validation.
        await db.exec('reset role; set role service_role');
        const catRes = (await one('select kiosk_get_catalog($1) as res', [tokenAHash])).res;
        assert.equal(catRes.ok, true);
        assert.equal(catRes.filters.length, 3);
        assert.equal(catRes.packages.length, 2);
        assert.equal(catRes.packages[0].package_code, 'STRIP_4');
        assert.equal(catRes.packages[0].price, 70000);
        assert.equal(catRes.packages[1].package_code, 'GRID_4');
        assert.equal(catRes.packages[1].price, 100000);

        // Invalid token rejected.
        const badTokenRes = (await one('select kiosk_get_catalog($1) as res', [sha256('z'.repeat(64))])).res;
        assert.equal(badTokenRes.ok, false);

        // Invalid copy count rejected (<2 or >8).
        const badCopyRes = (await one(
            'select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokenAHash, 'classic', 'STRIP_4', 9, 'PR-BAD-1', 'REF-BAD-1', 15]
        )).res;
        assert.equal(badCopyRes.ok, false);
        assert.equal(badCopyRes.error, 'invalid_print_copies');

        // Maintenance booth rejected.
        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select set_booth_operational_status($1,$2,$3)', [branchRow.id, boothB.id, 'maintenance']);
        await db.exec('reset role; set role service_role');
        const maintRes = (await one(
            'select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokenBHash, 'classic', 'STRIP_4', 2, 'PR-MAINT-1', 'REF-MAINT-1', 15]
        )).res;
        assert.equal(maintRes.ok, false);
        assert.equal(maintRes.error, 'booth_unavailable');

        // Restore K03 to ready.
        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select set_booth_operational_status($1,$2,$3)', [branchRow.id, boothB.id, 'ready']);
        await db.exec('reset role; set role service_role');

        // 4. Create valid order on K02: GRID_4 (100k) + 4 copies (2 extra * 20k) = 140,000 VND.
        const order1 = (await one(
            'select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokenAHash, 'mono', 'GRID_4', 4, 'PR-ORD-1', 'REF-1A', 15]
        )).res;
        assert.equal(order1.ok, true);
        assert.equal(order1.amount_vnd, 140000);

        // Verify order snapshot isolation: Owner updates GRID_4 price to 120k, existing order remains 140k.
        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select upsert_package_price($1,$2,$3,$4,$5)', [branchRow.id, 'GRID_4', 120000, 25000, true]);
        await db.exec('reset role; set role service_role');
        const order1StatusBefore = (await one('select kiosk_get_order_status($1,$2) as res', [tokenAHash, 'PR-ORD-1'])).res;
        assert.equal(order1StatusBefore.amount_vnd, 140000);
        assert.equal(order1StatusBefore.session, null);

        // Cross-booth isolation: K03 cannot inspect K02's order.
        const crossLookup = (await one('select kiosk_get_order_status($1,$2) as res', [tokenBHash, 'PR-ORD-1'])).res;
        assert.equal(crossLookup.ok, false);
        assert.equal(crossLookup.error, 'order_not_found');

        // 5. VNPay IPN validation cases:
        // 5a. Unknown ref -> 01 + anomaly
        const unknownIpn = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-UNKNOWN', '999', 140000, 'PHOTORAIN', '00', '00', 'NCB', '20261211100100']
        )).res;
        assert.equal(unknownIpn.rsp_code, '01');

        // 5b. Wrong amount -> 04 + anomaly
        const badAmtIpn = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-1A', '10001', 10000, 'PHOTORAIN', '00', '00', 'NCB', '20261211100100']
        )).res;
        assert.equal(badAmtIpn.rsp_code, '04');

        // 5c. Failed payment (with vnp_TransactionNo='0') -> 00, attempt=failed, order still pending_payment, no session
        const failIpn = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-1A', '0', 140000, 'PHOTORAIN', '24', '02', 'NCB', '20261211100100']
        )).res;
        assert.equal(failIpn.rsp_code, '00');
        const afterFail = (await one('select kiosk_get_order_status($1,$2) as res', [tokenAHash, 'PR-ORD-1'])).res;
        assert.equal(afterFail.order_status, 'pending_payment');
        assert.equal(afterFail.attempt.status, 'failed');
        assert.equal(afterFail.session, null);

        // 6. Retry payment creates new attempt REF-1B; IPN succeeds -> 1 session + 1 collection + 5 media_files!
        const retry1 = (await one(
            'select kiosk_retry_payment($1,$2,$3,$4) as res',
            [tokenAHash, 'PR-ORD-1', 'REF-1B', 15]
        )).res;
        assert.equal(retry1.ok, true);
        assert.equal(retry1.merchant_reference, 'REF-1B');

        const successIpn = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-1B', '14567890', 140000, 'PHOTORAIN', '00', '00', 'NCB', '20261211100300']
        )).res;
        assert.equal(successIpn.rsp_code, '00');
        assert.ok(successIpn.session_code);

        const afterPaid = (await one('select kiosk_get_order_status($1,$2) as res', [tokenAHash, 'PR-ORD-1'])).res;
        assert.equal(afterPaid.order_status, 'paid');
        assert.equal(afterPaid.session.code, successIpn.session_code);
        assert.equal(afterPaid.session.required_files, 5);

        // Verify collection slots created by schema trigger (final + shot_1..shot_4).
        await db.exec('reset role');
        const slots = await all(
            'select slot from media_files where collection_id = $1 order by position',
            [afterPaid.session.collection_id]
        );
        assert.deepEqual(slots.map((r) => r.slot), ['final', 'shot_1', 'shot_2', 'shot_3', 'shot_4']);

        // 7. Duplicate IPN on REF-1B -> 02, still only 1 session.
        await db.exec('set role service_role');
        const dupIpn = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-1B', '14567890', 140000, 'PHOTORAIN', '00', '00', 'NCB', '20261211100300']
        )).res;
        assert.equal(dupIpn.rsp_code, '02');

        // Late failed callback on already-paid REF-1B -> 02, does NOT overwrite paid, logs failed_after_paid anomaly.
        const lateFailIpn = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-1B', '14567890', 140000, 'PHOTORAIN', '99', '02', 'NCB', '20261211100400']
        )).res;
        assert.equal(lateFailIpn.rsp_code, '02');
        const statusStillPaid = (await one('select kiosk_get_order_status($1,$2) as res', [tokenAHash, 'PR-ORD-1'])).res;
        assert.equal(statusStillPaid.order_status, 'paid');
        assert.equal(statusStillPaid.attempt.status, 'paid');

        // Retry on already-paid order returns existing session without creating new attempt.
        const retryPaid = (await one(
            'select kiosk_retry_payment($1,$2,$3,$4) as res',
            [tokenAHash, 'PR-ORD-1', 'REF-1C', 15]
        )).res;
        assert.equal(retryPaid.already_paid, true);
        assert.equal(retryPaid.session_code, successIpn.session_code);

        // Busy booth check: K02 has an active granted session, so creating a second order on K02 is blocked!
        const busyRes = (await one(
            'select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokenAHash, 'classic', 'STRIP_4', 2, 'PR-ORD-BUSY', 'REF-BUSY', 15]
        )).res;
        assert.equal(busyRes.ok, false);
        assert.equal(busyRes.error, 'booth_busy');

        // Cross-booth session manipulation denied for K03; allowed for K02.
        const crossSess = (await one(
            'select kiosk_update_session_state($1,$2,$3) as res',
            [tokenBHash, successIpn.session_code, 'start']
        )).res;
        assert.equal(crossSess.ok, false);
        assert.equal(crossSess.error, 'session_not_found');

        const startSess = (await one(
            'select kiosk_update_session_state($1,$2,$3) as res',
            [tokenAHash, successIpn.session_code, 'start']
        )).res;
        assert.equal(startSess.ok, true);
        assert.equal(startSess.status, 'capturing');

        const completeSess = (await one(
            'select kiosk_update_session_state($1,$2,$3) as res',
            [tokenAHash, successIpn.session_code, 'complete']
        )).res;
        assert.equal(completeSess.ok, true);
        assert.equal(completeSess.status, 'completed');

        // 8. Two concurrent / duplicate paid attempts on the SAME order on K03 -> at most 1 session + duplicate_paid_attempt anomaly!
        const order2 = (await one(
            'select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokenBHash, 'classic', 'STRIP_4', 2, 'PR-ORD-2', 'REF-2A', 15]
        )).res;
        assert.equal(order2.ok, true);
        assert.equal(order2.amount_vnd, 70000);

        // Insert a second pending attempt on the same order (simulating a parallel attempt scenario).
        await db.exec(`
            reset role;
            insert into payment_attempts (order_id, merchant_reference, amount_vnd, status, expires_at)
            select id, 'REF-2B', amount_vnd, 'pending', now() + interval '15 minutes'
            from service_orders where code = 'PR-ORD-2';
            set role service_role;
        `);

        const [ipn2a, ipn2b] = await Promise.all([
            one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF-2A', '20001', 70000, 'PHOTORAIN', '00', '00', 'NCB', '20261211101000']),
            one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF-2B', '20002', 70000, 'PHOTORAIN', '00', '00', 'NCB', '20261211101000']),
        ]);
        assert.equal(ipn2a.res.rsp_code, '00');
        assert.equal(ipn2b.res.rsp_code, '00');

        await db.exec('reset role');
        const ord2Row = await one("select id, reconciliation_required from service_orders where code='PR-ORD-2'");
        assert.equal(ord2Row.reconciliation_required, true);
        const ord2Sessions = await all('select id from photo_sessions where order_id = $1', [ord2Row.id]);
        assert.equal(ord2Sessions.length, 1);

        // 9. Expired attempt & late paid IPN after expiry -> reconciliation_required = true, NO session issued.
        await db.exec('set role service_role');
        // Free K03 session first via owner so K03 can create order 3.
        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select release_booth_session($1,$2)', [branchRow.id, boothB.id]);
        await db.exec('reset role; set role service_role');

        const order3 = (await one(
            'select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokenBHash, 'film', 'STRIP_4', 2, 'PR-ORD-3', 'REF-3A', 15]
        )).res;
        assert.equal(order3.ok, true);

        // Force expiry in the past.
        await db.exec(`
            reset role;
            update payment_attempts set expires_at = now() - interval '2 minutes' where merchant_reference = 'REF-3A';
            update service_orders set expires_at = now() - interval '2 minutes' where code = 'PR-ORD-3';
            set role service_role;
        `);
        const expiredStatus = (await one('select kiosk_get_order_status($1,$2) as res', [tokenBHash, 'PR-ORD-3'])).res;
        assert.equal(expiredStatus.order_status, 'expired');
        assert.equal(expiredStatus.attempt.status, 'expired');

        const latePaidAfterExp = (await one(
            'select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF-3A', '30001', 70000, 'PHOTORAIN', '00', '00', 'NCB', '20261211103000']
        )).res;
        assert.equal(latePaidAfterExp.rsp_code, '00');
        assert.equal(latePaidAfterExp.late_paid_after_expiry, true);

        await db.exec('reset role');
        const ord3Row = await one("select id, status, reconciliation_required from service_orders where code='PR-ORD-3'");
        assert.equal(ord3Row.reconciliation_required, true);
        assert.equal((await all('select id from photo_sessions where order_id = $1', [ord3Row.id])).length, 0);

        // Verify anomalies recorded across all edge cases.
        const anomalyTypes = (await all('select anomaly_type from payment_anomalies')).map((r) => r.anomaly_type);
        for (const expectedType of ['unknown_reference', 'amount_mismatch', 'failed_after_paid', 'duplicate_paid_attempt', 'late_paid_after_expiry']) {
            assert.ok(anomalyTypes.includes(expectedType), `Missing expected anomaly type: ${expectedType}`);
        }

        // Verify Phase 1/2 deliver_shots=false package still allocates 1 slot ('final' only).
        const finalOnlyRow = await one(`
            insert into service_orders(code, branch_id, booth_id, package_id, amount_vnd, print_copies)
            select 'PR-FINAL-ONLY', '${branchRow.id}'::uuid, '${boothA.id}'::uuid, id, price_vnd, 2
            from packages where code = 'DEMO_FINAL'
            returning id
        `);
        const finalSession = await one(`
            insert into photo_sessions(code, order_id, booth_id, branch_id)
            values ('SS-FINAL-ONLY', '${finalOnlyRow.id}'::uuid, '${boothA.id}'::uuid, '${branchRow.id}'::uuid)
            returning id
        `);
        const finalProgress = await one('select required_files, missing_slots from collection_progress where session_id = $1', [finalSession.id]);
        assert.equal(finalProgress.required_files, 1);
        assert.deepEqual(finalProgress.missing_slots, ['final']);

        console.log('PASS Phase 3 DB migration, catalogue/snapshots, kiosk isolation, VNPay IPN atomicity, concurrency/anomalies, and RBAC');
    } finally {
        await db.close();
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
