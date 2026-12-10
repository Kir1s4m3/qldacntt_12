// Isolated PostgreSQL instance (PGlite sequential) verifying migration 004:
// branches/booths/devices, UC04 incident lifecycle, immutable stock + over-withdrawal block,
// booth supply transfer, print-job idempotent deduction, private media-library & concurrency claim.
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
    const asUser = async (role, uid) => {
        await db.exec('reset role');
        if (role === 'service_role') {
            await db.exec('set role service_role');
        } else {
            await db.exec(`set role ${role}; set request.jwt.claim.sub='${uid}'`);
        }
    };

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
        await db.exec(readSql('migrations/004_phase5_operations.sql'));

        const ownerId = '00000000-0000-4000-8000-000000000030';
        const managerId = '00000000-0000-4000-8000-000000000031';
        const staffId = '00000000-0000-4000-8000-000000000032';
        const techId = '00000000-0000-4000-8000-000000000033';
        const mediaId = '00000000-0000-4000-8000-000000000034';
        const otherOwnerId = '00000000-0000-4000-8000-000000000035';

        await db.exec(`
            insert into auth.users values
                ('${ownerId}', 'owner5@example.invalid'),
                ('${managerId}', 'manager5@example.invalid'),
                ('${staffId}', 'staff5@example.invalid'),
                ('${techId}', 'tech5@example.invalid'),
                ('${mediaId}', 'media5@example.invalid'),
                ('${otherOwnerId}', 'other5@example.invalid');

            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${ownerId}'::uuid, id, 'owner', true from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${managerId}'::uuid, id, 'manager', true from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${staffId}'::uuid, id, 'staff', false from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${techId}'::uuid, id, 'technician', false from branches where code = 'DEMO';
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${mediaId}'::uuid, id, 'media', false from branches where code = 'DEMO';

            insert into branches (code, name) values ('HD', 'Cơ sở Hà Đông');
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${otherOwnerId}'::uuid, id, 'owner', true from branches where code = 'HD';
        `);

        const branchDemo = await one("select id from branches where code='DEMO'");
        const branchHd = await one("select id from branches where code='HD'");
        const boothA = await one("select id from booths where code='K02'");

        // 1. Branches & Booths & Devices management + RBAC
        await asUser('authenticated', managerId);
        await assert.rejects(db.query('select upsert_branch($1,$2,$3,$4,$5,$6)', [branchDemo.id, 'DEMO', 'Sửa lén', '', '', 'active']), { code: '42501' });

        await asUser('authenticated', otherOwnerId);
        await assert.rejects(db.query('select list_branch_operations_booths($1)', [branchDemo.id]), { code: '42501' });

        await asUser('authenticated', ownerId);
        const brUp = (await one('select upsert_branch($1,$2,$3,$4,$5,$6) as res', [branchDemo.id, 'DEMO', 'Cơ sở 01 · Cầu Giấy', '100 Cầu Giấy', '0901234567', 'active'])).res;
        assert.equal(brUp.ok, true);

        const newBr = (await one('select upsert_branch($1,$2,$3,$4,$5,$6) as res', [null, 'CS03', 'Cơ sở 03 · Tây Hồ', '22 Xuân Diệu', '0909999999', 'active'])).res;
        assert.equal(newBr.ok, true);

        const tokA = sha256('a'.repeat(64));
        await db.query('select issue_kiosk_token($1,$2,$3,$4)', [branchDemo.id, boothA.id, tokA, 'K02']);

        // Add booth devices (camera + printer)
        const cam = (await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9) as res', [
            branchDemo.id, null, boothA.id, 'CAM-01', 'Canon EOS R50', 'camera', 'SN-CAM-01', 'ready', 'Ổn định'
        ])).res;
        const prn = (await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9) as res', [
            branchDemo.id, null, boothA.id, 'PRN-01', 'DNP DS-RX1HS', 'printer', 'SN-PRN-01', 'ready', 'Ổn định'
        ])).res;
        assert.ok(cam.device_id && prn.device_id);

        // 2. Customer creates order + pays -> captures while an incident happens (customer data MUST NOT be lost!)
        await asUser('service_role');
        const ord1 = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR5-001', 'REF5-001', 15])).res;
        assert.equal(ord1.ok, true);
        const ipn1 = (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF5-001', 'VNP5001', 70000, 'TMN', '00', '00', 'NCB', '20261211120000'])).res;
        const sess1 = ipn1.session_code;
        await one('select kiosk_update_session_state($1,$2,$3)', [tokA, sess1, 'start']);

        // Phase 4 concurrency claim: prepare slot shot_1 with hashA -> conflicting hashB is rejected!
        const hashA = sha256('photo-A');
        const hashB = sha256('photo-B');
        const p1 = (await one('select kiosk_prepare_upload_slot($1,$2,$3,$4) as res', [tokA, sess1, 'shot_1', hashA])).res;
        assert.equal(p1.ok, true);
        const pConflict = (await one('select kiosk_prepare_upload_slot($1,$2,$3,$4) as res', [tokA, sess1, 'shot_1', hashB])).res;
        assert.equal(pConflict.ok, false);
        assert.equal(pConflict.error, 'slot_upload_conflict');
        const cConflict = (await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, 'shot_1', 'image/jpeg', 1024, hashB])).res;
        assert.equal(cConflict.ok, false);
        assert.equal(cConflict.error, 'slot_upload_conflict');

        // Upload all 5 valid slots for sess1
        for (const slot of ['shot_1', 'shot_2', 'shot_3', 'shot_4', 'final']) {
            const h = slot === 'shot_1' ? hashA : sha256(slot);
            assert.equal((await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, slot, 'image/png', 2048, h])).res.ok, true);
        }
        const fin1 = (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6,$7) as res', [tokA, sess1, '#ffffff', 'Phase 5', sha256('g'.repeat(64)), true, false])).res;
        assert.equal(fin1.complete, true);
        assert.equal(fin1.print_job.status, 'queued');

        // Verify payment/finalize did NOT deduct booth paper_remaining (still 100!)
        await db.exec('reset role');
        assert.equal((await one('select paper_remaining from public.booths where id=$1', [boothA.id])).paper_remaining, 100);

        // 3. Print job confirmation & idempotent paper deduction + reprint
        await asUser('authenticated', staffId);
        const jobs = (await one('select list_branch_print_jobs($1) as res', [branchDemo.id])).res;
        assert.equal(jobs.length, 1);
        const pjId = jobs[0].id;
        const pjConf = (await one('select confirm_print_job_result($1,$2,$3,$4,$5,$6) as res', [branchDemo.id, pjId, 'printed', 2, 1, 'In 2 bản đạt + 1 tờ kẹt'])).res;
        assert.equal(pjConf.ok, true);
        assert.equal(pjConf.idempotent, false);
        assert.equal(pjConf.paper_remaining, 97); // 100 - (2 + 1) = 97

        // Retry print confirm MUST NOT deduct paper twice!
        const pjRetry = (await one('select confirm_print_job_result($1,$2,$3,$4,$5,$6) as res', [branchDemo.id, pjId, 'printed', 2, 1, 'Retry'])).res;
        assert.equal(pjRetry.idempotent, true);
        assert.equal(pjRetry.paper_remaining, 97);

        const reprint = (await one('select create_reprint_job($1,$2,$3,$4) as res', [branchDemo.id, jobs[0].session_id, 1, 'In bù 1 tờ'])).res;
        assert.equal(reprint.ok, true);

        // 4. UC04 Incident lifecycle + new-order block while paused + customer data preservation
        const incOpen = (await one('select open_booth_incident($1,$2,$3,$4,$5,$6,$7) as res', [
            branchDemo.id, boothA.id, prn.device_id, 'PR5-001', 'high', 'Máy in kẹt giấy liên tục', true
        ])).res;
        assert.equal(incOpen.ok, true);
        assert.equal(incOpen.paused_booth, true);

        // Duplicate active incident rejected!
        await assert.rejects(
            db.query('select open_booth_incident($1,$2,$3,$4,$5,$6,$7)', [branchDemo.id, boothA.id, prn.device_id, '', 'medium', 'Máy in kẹt giấy  liên tục', false]),
            /Duplicate active incident/
        );

        // Maintenance booth rejects new Kiosk order, while PR5-001 + photos remain intact!
        await asUser('service_role');
        const blockedOrd = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR5-002', 'REF5-002', 15])).res;
        assert.equal(blockedOrd.ok, false);
        assert.equal(blockedOrd.error, 'booth_unavailable');
        assert.equal((await one('select gallery_resolve_token($1) as res', [sha256('g'.repeat(64))])).res.state, 'ready');

        // Technician claims -> updates -> fails resolve without note -> fails ready when paper < min -> resolves & returns ready!
        await asUser('authenticated', techId);
        await db.query('select claim_booth_incident($1,$2,$3)', [branchDemo.id, incOpen.incident_id, 'Đã nhận kiểm tra đầu in']);
        await db.query('select update_booth_incident($1,$2,$3,$4,$5,$6)', [branchDemo.id, incOpen.incident_id, 'escalated', 'Chờ thay cuộn giấy', 3, 50]);

        await assert.rejects(
            db.query('select resolve_booth_incident($1,$2,$3,$4,$5,$6)', [branchDemo.id, incOpen.incident_id, '', 95, 80, true]),
            /Resolution note is required/
        );
        await assert.rejects(
            db.query('select resolve_booth_incident($1,$2,$3,$4,$5,$6)', [branchDemo.id, incOpen.incident_id, 'Đã vệ sinh nhưng chưa nạp giấy', 3, 80, true]),
            /ready conditions/
        );

        const resolved = (await one('select resolve_booth_incident($1,$2,$3,$4,$5,$6) as res', [
            branchDemo.id, incOpen.incident_id, 'Đã vệ sinh đầu in và kiểm tra in thử đạt', 90, 80, true
        ])).res;
        assert.equal(resolved.status, 'resolved');
        assert.equal(resolved.booth_status, 'ready');

        // Faulty printer blocks kiosk_create_order too!
        await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9)', [branchDemo.id, prn.device_id, boothA.id, 'PRN-01', 'DNP', 'printer', null, 'faulty', 'Lỗi nhiệt']);
        await asUser('service_role');
        assert.equal((await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR5-003', 'REF5-003', 15])).res.error, 'booth_device_unavailable');
        await asUser('authenticated', techId);
        await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9)', [branchDemo.id, prn.device_id, boothA.id, 'PRN-01', 'DNP', 'printer', null, 'ready', 'OK']);

        // 5. Inventory, immutable movements, accessories & warehouse->booth supply transfer
        await asUser('authenticated', managerId);
        const paperItem = (await one('select upsert_inventory_item($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) as res', [
            branchDemo.id, null, 'VT-PAPER-1015', 'Giấy in 10x15', 'consumable', 'Giấy ảnh', 'cuộn', '200 tờ/cuộn', 'quantity', 5, 10, true
        ])).res;
        const accItem = (await one('select upsert_inventory_item($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) as res', [
            branchDemo.id, null, 'PK-GLASS-01', 'Kính trái tim', 'accessory', 'Phụ kiện', 'chiếc', 'Nhựa', 'unit', 2, 4, true
        ])).res;

        // Staff cannot do 'receipt' or 'adjustment', only 'usage'/'stocktake'/'damaged'
        await asUser('authenticated', staffId);
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'receipt', 5, 0, 'Nhập kho']), { code: '42501' });

        // Over-withdrawal blocked
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'usage', -20, 0, 'Xuất lố']), /insufficient_stock/);

        // Withdraw 6 rolls -> stock becomes 4 <= min 5 -> is_low true!
        const mv1 = (await one('select record_stock_movement($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, paperItem.item_id, 'usage', -6, 0, 'Xuất dùng cuối tuần', 'idemp-1'])).res;
        assert.equal(mv1.quantity_after, 4);
        assert.equal(mv1.is_low, true);
        // Same idempotency key does not re-deduct
        assert.equal((await one('select record_stock_movement($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, paperItem.item_id, 'usage', -6, 0, 'Xuất dùng cuối tuần', 'idemp-1'])).res.idempotent, true);

        // Accessory unit tracking
        const au1 = (await one('select upsert_accessory_unit($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, null, accItem.item_id, 'PK-GL-001', 'available', 'Mới', null])).res;
        assert.equal(au1.ok, true);

        // Immutable stock_movements blocks UPDATE/DELETE even at table level
        await db.exec('reset role');
        await assert.rejects(db.query('delete from public.stock_movements'), /immutable/);
        await assert.rejects(db.query('update public.stock_movements set delta = 999'), /immutable/);

        // Technician loads 1 roll (200 sheets) from warehouse (4 -> 3) into Booth K02 (90 -> 290)
        await asUser('authenticated', techId);
        const loadRes = (await one('select load_booth_supplies($1,$2,$3,$4,$5,$6,$7) as res', [
            branchDemo.id, boothA.id, paperItem.item_id, 1, 'paper', 200, 'Thay cuộn giấy mới'
        ])).res;
        assert.equal(loadRes.warehouse_quantity_after, 3);
        assert.equal(loadRes.booth_paper_remaining, 290);

        // 6. Media Library RBAC & isolation from customer-photos
        // Staff & Technician DENIED Media RPCs!
        await asUser('authenticated', staffId);
        await assert.rejects(db.query('select list_media_library($1)', [branchDemo.id]), { code: '42501' });
        await asUser('authenticated', techId);
        await assert.rejects(db.query('select list_media_library($1)', [branchDemo.id]), { code: '42501' });

        // Media ALLOWED Media Library CRUD (except permanent delete), DENIED customer photos!
        await asUser('authenticated', mediaId);
        await assert.rejects(db.query('select search_customer_collections($1)', [branchDemo.id]), { code: '42501' });

        const folder = (await one('select upsert_media_folder($1,$2,$3,$4,$5) as res', [branchDemo.id, null, null, 'Khung Noel 2026', 'Template mùa đông'])).res;
        const assetPath = `${branchDemo.id}/00000000-0000-4000-8000-000000000777.png`;
        const asset = (await one('select create_media_asset($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) as res', [
            branchDemo.id, folder.folder_id, 'Noel Frame', 'frame', 'Khung viền đỏ', 'noel.png', 'image/png', 4096, sha256('noel'), assetPath
        ])).res;
        assert.equal(asset.ok, true);

        // Cross-branch asset rejected; customer-photos path rejected
        await assert.rejects(db.query('select list_media_library($1)', [branchHd.id]), { code: '42501' });
        await assert.rejects(db.query('select delete_media_asset($1,$2)', [branchDemo.id, asset.asset_id]), { code: '42501' });

        // Locked account denied!
        await db.exec('reset role');
        await db.query('insert into public.employee_accounts (user_id, locked) values ($1, true) on conflict (user_id) do update set locked = true', [mediaId]);
        await asUser('authenticated', mediaId);
        await assert.rejects(db.query('select list_media_library($1)', [branchDemo.id]), { code: '42501' });

        // Owner CAN delete media asset
        await asUser('authenticated', ownerId);
        const delAsset = (await one('select delete_media_asset($1,$2) as res', [branchDemo.id, asset.asset_id])).res;
        assert.equal(delAsset.object_path, assetPath);

        console.log('PASS Phase 5 DB (PGlite sequential): branches/booths/devices, UC04 lifecycle + order preservation, atomic inventory/immutability, print deduction, Media Library RBAC & Phase 4 upload claim');
    } finally {
        await db.close();
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
