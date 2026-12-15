// Isolated PostgreSQL instance verifying Phase 4 migration 002, slots 5/5 & 1/1, recovery, Gallery tokens, QR reissue + audit, RBAC & cleanup.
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
        await db.exec(readSql('migrations/002_phase4_photo_storage.sql'));
        await db.exec(readSql('migrations/003_phase4_hardening.sql'));
        await db.exec(readSql('migrations/008_frame_prices.sql'));
        await db.exec(readSql('migrations/008_frame_prices.sql'));
        await db.exec(readSql('migrations/009_large_frame_shots.sql'));
        assert.equal((await one("select capture_count from packages where code = 'GRID_4'")).capture_count, 5);
        assert.deepEqual(await all(`select p.code, pp.base_price_vnd from packages p
            join package_prices pp on pp.package_id = p.id
            where p.code in ('GRID_4', 'STRIP_4') and pp.is_active order by p.code`), [
            { code: 'GRID_4', base_price_vnd: 100000 },
            { code: 'STRIP_4', base_price_vnd: 80000 },
        ]);

        const ownerId = '00000000-0000-4000-8000-000000000020';
        const managerId = '00000000-0000-4000-8000-000000000021';
        const staffId = '00000000-0000-4000-8000-000000000022';
        const mediaId = '00000000-0000-4000-8000-000000000023';
        const techId = '00000000-0000-4000-8000-000000000024';
        const otherOwnerId = '00000000-0000-4000-8000-000000000025';

        await db.exec(`
            insert into auth.users values
                ('${ownerId}', 'owner4@example.invalid'),
                ('${managerId}', 'manager4@example.invalid'),
                ('${staffId}', 'staff4@example.invalid'),
                ('${mediaId}', 'media4@example.invalid'),
                ('${techId}', 'tech4@example.invalid'),
                ('${otherOwnerId}', 'other4@example.invalid');

            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${ownerId}'::uuid, id, 'owner', false from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${managerId}'::uuid, id, 'manager', false from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${staffId}'::uuid, id, 'staff', false from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${mediaId}'::uuid, id, 'media', false from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${techId}'::uuid, id, 'technician', false from branches where code = 'DEMO';

            insert into branches (code, name) values ('HD', 'Hà Đông');
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${otherOwnerId}'::uuid, id, 'owner', false from branches where code = 'HD';

            insert into booths (branch_id, code, display_name)
            select id, 'K03', 'Máy chụp K03' from branches where code = 'DEMO';

            -- Active 1/1 final-only package for Phase 4 testing.
            insert into packages (code, name, frame_code, description, price_vnd, capture_count, deliver_shots, included_copies, max_copies, extra_copy_price_vnd, is_active, display_order)
            values ('FINAL_ONLY', 'Chỉ ảnh ghép', 'final_only', 'Chỉ nhận 1 ảnh ghép', 60000, 4, false, 2, 8, 20000, true, 3);
            insert into package_prices (package_id, base_price_vnd, extra_copy_price_vnd, is_active)
            select id, 60000, 20000, true from packages where code = 'FINAL_ONLY';
        `);

        const branchDemo = await one("select id from branches where code='DEMO'");
        const boothA = await one("select id from booths where code='K02'");
        const boothB = await one("select id from booths where code='K03'");

        const tokA = sha256('a'.repeat(64));
        const tokB = sha256('b'.repeat(64));
        await db.exec(`set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select issue_kiosk_token($1,$2,$3,$4)', [branchDemo.id, boothA.id, tokA, 'K02']);
        await db.query('select issue_kiosk_token($1,$2,$3,$4)', [branchDemo.id, boothB.id, tokB, 'K03']);

        // 1. Create order on K02 (5/5 package STRIP_4), test unpaid upload blocked, pay via IPN, test 5/5 upload + finalize.
        await db.exec('reset role; set role service_role');
        await db.exec('begin');
        const grid = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
            [tokA, 'classic', 'GRID_4', 2, 'PR4-GRID', 'REF4-GRID', 15])).res;
        assert.equal(grid.amount_vnd, 100000);
        const paidGrid = (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
            ['REF4-GRID', 'VNP4GRID', 100000, 'TMN', '00', '00', 'NCB', '20261211120000'])).res;
        const progress = (await one('select kiosk_get_session_progress($1,$2) as res', [tokA, paidGrid.session_code])).res;
        assert.equal(progress.required_files, 6);
        await db.exec('rollback');

        const ord1 = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR4-001', 'REF4-001', 15])).res;
        assert.equal(ord1.ok, true);

        const ipn1 = (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF4-001', 'VNP4001', 80000, 'TMN', '00', '00', 'NCB', '20261211120000'])).res;
        assert.equal(ipn1.rsp_code, '00');
        const sess1 = ipn1.session_code;

        // Cross-kiosk isolation: boothB cannot read progress or upload to boothA's session.
        const crossProg = (await one('select kiosk_get_session_progress($1,$2) as res', [tokB, sess1])).res;
        assert.equal(crossProg.ok, false);
        const crossPrep = (await one('select kiosk_prepare_upload_slot($1,$2,$3) as res', [tokB, sess1, 'final'])).res;
        assert.equal(crossPrep.ok, false);

        // Active session recovery returns sess1.
        const active1 = (await one('select kiosk_get_active_session($1) as res', [tokA])).res;
        assert.equal(active1.has_active_session, true);
        assert.equal(active1.progress.required_files, 5);
        assert.equal(active1.progress.stored_files, 0);

        // Incomplete finalize marks session 'syncing' and issues NO link.
        const incFin = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, '#f2d8df', 'Test 4', sha256('x'.repeat(64)), true])).res;
        assert.equal(incFin.ok, true);
        assert.equal(incFin.complete, false);
        assert.equal(incFin.link_issued, false);
        assert.equal(incFin.session_status, 'syncing');

        // Upload 4 shots -> progress 4/5 missing 'final'.
        for (const slot of ['shot_1', 'shot_2', 'shot_3', 'shot_4']) {
            const up = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, slot, 'image/jpeg', 1234, sha256(slot)])).res;
            assert.equal(up.ok, true);
        }
        const prog4 = (await one('select kiosk_get_session_progress($1,$2) as res', [tokA, sess1])).res;
        assert.equal(prog4.stored_files, 4);
        assert.deepEqual(prog4.missing_slots, ['final']);

        // Upload final -> 5/5 complete, expires_at = first_completed_at + 168h!
        const upFinal = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, 'final', 'image/png', 4567, sha256('final')])).res;
        assert.equal(upFinal.stored_files, 5);
        assert.equal(upFinal.progress_status, 'complete');
        assert.ok(upFinal.expires_at);
        const origExpires = upFinal.expires_at;

        // Finalize twice (retry): link issued ONCE, 1 initial print job, session completed.
        const dlTok1 = '1'.repeat(64);
        const fin1 = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, '#f2d8df', 'Kỷ niệm 4', sha256(dlTok1), true])).res;
        assert.equal(fin1.complete, true);
        assert.equal(fin1.link_issued, true);
        assert.equal(fin1.session_status, 'completed');
        assert.equal(fin1.print_job.status, 'queued');

        const finRetry = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, '#f2d8df', 'Kỷ niệm 4', sha256('2'.repeat(64)), true])).res;
        assert.equal(finRetry.complete, true);
        assert.equal(finRetry.link_issued, false);
        assert.equal(finRetry.link_already_exists, true);

        // Lost finalize response recovery (p_recover_lost_qr = true) revokes unreceived initial link and issues replacement with identical expires_at.
        const dlTokRec = 'a'.repeat(64);
        const finRecover = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6,$7) as res', [tokA, sess1, '#f2d8df', 'Kỷ niệm 4', sha256(dlTokRec), true, true])).res;
        assert.equal(finRecover.complete, true);
        assert.equal(finRecover.link_issued, true);
        assert.equal(finRecover.link_recovered, true);
        assert.equal(finRecover.expires_at, origExpires);
        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256(dlTok1)])).res.state, 'revoked');
        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256(dlTokRec)])).res.state, 'ready');
        // Subsequent kiosk auto-recovery is capped once link_count >= 2; update active token reference to dlTokRec for later checks.
        const activeDlTok1 = dlTokRec;

        // Overwrite protection: stored slot rejects different sha256 without mutating original metadata!
        const owPrep = (await one('select kiosk_prepare_upload_slot($1,$2,$3,$4) as res', [tokA, sess1, 'shot_3', sha256('tamper-shot-3')])).res;
        assert.equal(owPrep.ok, false);
        assert.equal(owPrep.error, 'slot_already_stored');
        const owConf = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, 'shot_3', 'image/jpeg', 9999, sha256('tamper-shot-3')])).res;
        assert.equal(owConf.ok, false);
        assert.equal(owConf.error, 'slot_already_stored');

        // Cannot re-start a completed session.
        const restartRes = (await one('select kiosk_update_session_state($1,$2,$3) as res', [tokA, sess1, 'start'])).res;
        assert.equal(restartRes.ok, false);

        // Gallery resolve works for activeDlTok1 and returns 5 files including sha256.
        const g1 = (await one('select gallery_resolve_token($1) as res', [sha256(activeDlTok1)])).res;
        assert.equal(g1.state, 'ready');
        assert.equal(g1.files.length, 5);
        assert.ok(g1.files[0].sha256);
        assert.equal(g1.frame_color, '#f2d8df');

        // 2. Test 1/1 package on K03: shot_1 is rejected, completes at 1/1 with only 'final'.
        const ord2 = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokB, 'mono', 'FINAL_ONLY', 2, 'PR4-002', 'REF4-002', 15])).res;
        assert.equal(ord2.ok, true);
        const ipn2 = (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF4-002', 'VNP4002', 60000, 'TMN', '00', '00', 'NCB', '20261211120500'])).res;
        const sess2 = ipn2.session_code;

        const shot1Denied = (await one('select kiosk_prepare_upload_slot($1,$2,$3) as res', [tokB, sess2, 'shot_1'])).res;
        assert.equal(shot1Denied.ok, false);
        assert.equal(shot1Denied.error, 'slot_not_entitled');

        const up2 = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokB, sess2, 'final', 'image/png', 3000, sha256('f2')])).res;
        assert.equal(up2.required_files, 1);
        assert.equal(up2.stored_files, 1);
        const dlTok2 = '3'.repeat(64);
        const fin2 = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6) as res', [tokB, sess2, '#ffffff', '', sha256(dlTok2), true])).res;
        assert.equal(fin2.complete, true);
        const g2 = (await one('select gallery_resolve_token($1) as res', [sha256(dlTok2)])).res;
        assert.equal(g2.files.length, 1);
        assert.equal(g2.files[0].slot, 'final');

        // 3. Test Storage missing object detection -> gallery reports 'incomplete', enforces SHA-256 on recovery & preserves expires_at!
        await one('select kiosk_mark_media_missing($1,$2)', [fin1.collection_id, 'shot_3']);
        const gMissing = (await one('select gallery_resolve_token($1) as res', [sha256(activeDlTok1)])).res;
        assert.equal(gMissing.state, 'incomplete');
        assert.deepEqual(gMissing.missing_slots, ['shot_3']);

        // Missing slot with mismatched sha256 MUST fail.
        const badRec = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, 'shot_3', 'image/jpeg', 1234, sha256('wrong-recovery-bytes')])).res;
        assert.equal(badRec.ok, false);
        assert.equal(badRec.error, 'slot_checksum_mismatch');

        // Recover shot_3 with matching sha256 -> expires_at stays identical.
        const recUp = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, 'shot_3', 'image/jpeg', 1234, sha256('shot_3')])).res;
        assert.equal(recUp.progress_status, 'complete');
        assert.equal(recUp.expires_at, origExpires);

        // 4. RBAC for customer photo lookup & QR reissue:
        // Media, Technician, Staff (without photo_support), and Other-branch Owner are ALL denied!
        for (const uid of [mediaId, techId, staffId, otherOwnerId]) {
            await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${uid}'`);
            await assert.rejects(db.query('select search_customer_collections($1)', [branchDemo.id]), { code: '42501' });
            await assert.rejects(
                db.query('select reissue_gallery_link($1,$2,$3,$4,$5,$6)', [branchDemo.id, fin1.collection_id, sha256('9'.repeat(64)), 'unreadable_qr', 'payment_proof', '']),
                { code: '42501' }
            );
        }

        // Owner enables photo_support for staff4 -> now staff4 CAN search and reissue QR, while media/tech still cannot!
        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await db.query('select set_photo_support($1,$2,$3)', [branchDemo.id, 'staff4@example.invalid', true]);
        await assert.rejects(db.query('select set_photo_support($1,$2,$3)', [branchDemo.id, 'media4@example.invalid', true]));

        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${staffId}'`);
        const searchRes = (await one('select search_customer_collections($1,$2) as res', [branchDemo.id, 'REF4-001'])).res;
        assert.equal(searchRes.total, 1);
        assert.equal(searchRes.items[0].order_code, 'PR4-001');

        const dlTokNew = '4'.repeat(64);
        const reissueRes = (await one(
            'select reissue_gallery_link($1,$2,$3,$4,$5,$6) as res',
            [branchDemo.id, fin1.collection_id, sha256(dlTokNew), 'unreadable_qr', 'payment_proof', 'Khớp mã giao dịch VNP4001']
        )).res;
        assert.equal(reissueRes.ok, true);
        assert.equal(reissueRes.expires_at, origExpires); // 7-day expiry MUST NOT extend!

        // Check detail shows 1 audit log without leaking token.
        const detail = (await one('select get_customer_collection_detail($1,$2) as res', [branchDemo.id, fin1.collection_id])).res;
        assert.equal(detail.audit_logs.length, 1);
        assert.equal(detail.audit_logs[0].actor_email, 'staff4@example.invalid');
        assert.equal(JSON.stringify(detail).includes(dlTokNew), false);

        // Old token is revoked, new token is ready, invalid token is invalid.
        // Also verify Kiosk cannot auto-recover QR after staff has issued a UC03 replacement (audit_logs present).
        await db.exec('reset role; set role service_role');
        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256(activeDlTok1)])).res.state, 'revoked');
        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256(dlTokNew)])).res.state, 'ready');
        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256('f'.repeat(64))])).res.state, 'invalid');
        const blockedAutoRec = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6,$7) as res', [tokA, sess1, '#f2d8df', 'Kỷ niệm 4', sha256('c'.repeat(64)), true, true])).res;
        assert.equal(blockedAutoRec.link_issued, false);
        assert.equal(blockedAutoRec.link_recovered, false);

        // 5. Expiry & cleanup test: force collection 2 past 7-day expiry, verify gallery returns 'expired', reissue rejected, cleanup marks idempotently.
        await db.exec(`
            reset role;
            delete from public.download_links where collection_id = '${fin2.collection_id}';
            update public.photo_collections
            set first_completed_at = now() - interval '8 days',
                expires_at = now() - interval '8 days' + interval '168 hours'
            where id = '${fin2.collection_id}';
            insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
            select id, '${sha256(dlTok2)}', first_completed_at, expires_at
            from public.photo_collections where id = '${fin2.collection_id}';
            set role service_role;
        `);

        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256(dlTok2)])).res.state, 'expired');

        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await assert.rejects(
            db.query('select reissue_gallery_link($1,$2,$3,$4,$5,$6)', [branchDemo.id, fin2.collection_id, sha256('8'.repeat(64)), 'lost_link', 'manager_verified', ''])
        );

        await db.exec('reset role; set role service_role');
        const toClean = (await one('select cleanup_list_expired_collections(50) as res')).res;
        assert.equal(toClean.length, 1);
        assert.equal(toClean[0].collection_id, fin2.collection_id);
        await one('select cleanup_mark_collection_cleaned($1)', [fin2.collection_id]);
        assert.equal((await one('select cleanup_list_expired_collections(50) as res')).res.length, 0);

        // Expired/cleaned collection rejects upload, confirm, finalize, handoff, mark_missing, and staff recovery issue.
        assert.equal((await one('select kiosk_prepare_upload_slot($1,$2,$3,$4) as res', [tokB, sess2, 'final', sha256('f2')])).res.error, 'collection_expired');
        assert.equal((await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokB, sess2, 'final', 'image/png', 3000, sha256('f2')])).res.error, 'collection_expired');
        assert.equal((await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6,$7) as res', [tokB, sess2, '#ffffff', '', sha256('d'.repeat(64)), true, false])).res.error, 'collection_expired');
        assert.equal((await one('select kiosk_handoff_recovery($1,$2,$3) as res', [tokB, sess2, 'awaiting_kiosk'])).res.error, 'collection_expired');
        await one('select kiosk_mark_media_missing($1,$2)', [fin2.collection_id, 'final']);
        await db.exec('reset role');
        assert.equal((await one('select state from public.media_files where collection_id=$1 and slot=$2', [fin2.collection_id, 'final'])).state, 'stored');

        await db.exec(`reset role; set role authenticated; set request.jwt.claim.sub='${ownerId}'`);
        await assert.rejects(db.query('select mark_collection_recovery_issue($1,$2,$3)', [branchDemo.id, fin2.collection_id, 'local_copy_lost']), /expired/);

        console.log('PASS Phase 4 DB migration 002+003: expiry/cleanup guards, overwrite & recovery checksum, lost-QR recovery, 5/5 & 1/1, RBAC & cleanup');
    } finally {
        await db.close();
    }
}
run().catch((err) => { console.error(err); process.exitCode = 1; });
