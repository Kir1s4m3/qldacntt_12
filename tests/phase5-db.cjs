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

        if (process.argv.includes('--install')) {
            await db.exec(readSql('install.sql'));
        } else {
            await db.exec(readSql('schema.sql'));
            await db.exec(readSql('rls.sql'));
            await db.exec(readSql('seed.sql'));
            await db.exec(readSql('migrations/001_phase3_services_payments.sql'));
            await db.exec(readSql('migrations/002_phase4_photo_storage.sql'));
            await db.exec(readSql('migrations/003_phase4_hardening.sql'));
            await db.exec(readSql('migrations/004_phase5_operations.sql'));
            await db.exec(readSql('migrations/005_phase5_hardening.sql'));
            await db.exec(readSql('migrations/010_simulated_printing.sql'));
            await db.exec(readSql('migrations/014_payment_and_account_audit.sql'));
            await db.exec(readSql('migrations/015_social_photo_consent.sql'));
            await db.exec(readSql('migrations/016_media_photo_folders.sql'));
        }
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

        // TK_017/018: only effective, authorized changes appear in branch history.
        const history = async site => (await one('select account_change_history($1) as entries',[site])).entries;
        const setLock = value => db.query('select set_employee_lock($1,$2)',['staff5@example.invalid',value]);
        const setSupport = value => db.query('select set_photo_support($1,$2,$3)',[branchDemo.id,'staff5@example.invalid',value]);
        await asUser('authenticated',managerId);
        await assert.rejects(setLock(true),{code:'42501'});
        await assert.rejects(setSupport(true),{code:'42501'});
        await assert.rejects(history(branchDemo.id),{code:'42501'});
        await asUser('authenticated',ownerId);
        assert.deepEqual(await history(branchDemo.id),[]);
        await setLock(true);
        await setLock(true);
        await setLock(false);
        await setSupport(true);
        await setSupport(true);
        await setSupport(false);
        const changes=await history(branchDemo.id);
        assert.equal(changes.length,4);
        for (const action of ['employee_lock','photo_support']) {
            const events=changes.filter(x=>x.action===action);
            assert.equal(events.length,2);
            assert.ok(events.every(x=>x.actor==='owner5@example.invalid' && x.employee==='staff5@example.invalid'
                && x.recorded_at && x.previous!==x.current_value));
            assert.deepEqual(events.map(x=>x.current_value).sort(),[false,true]);
        }
        await asUser('authenticated',otherOwnerId);
        await assert.rejects(history(branchDemo.id),{code:'42501'});
        assert.deepEqual(await history(branchHd.id),[]);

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

        // Exercise the same inspection RPC and refreshed list used by the equipment form.
        const inspect = (status, paper) => db.query(
            'select record_booth_inspection($1,$2,$3,$4,$5,$6)',
            [branchDemo.id, boothA.id, status, paper, 80, 'Kiểm tra máy']
        );
        const savedStatus = async () => {
            const { booths } = await one('select list_branch_operations_booths($1) as booths', [branchDemo.id]);
            return booths.find(row => row.booth_id === boothA.id).operational_status;
        };
        await inspect('maintenance', 100);
        await assert.rejects(inspect('ready', 0), /booth_supplies_low/);
        assert.equal(await savedStatus(), 'maintenance');
        await inspect('ready', 100);
        assert.equal(await savedStatus(), 'ready');

        // 2. Customer creates order + pays -> captures while an incident happens (customer data MUST NOT be lost!)
        await asUser('service_role');
        const ord1 = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR5-001', 'REF5-001', 15])).res;
        assert.equal(ord1.ok, true);
        const ipn1 = (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF5-001', 'VNP5001', ord1.amount_vnd, 'TMN', '00', '00', 'NCB', '20261211120000'])).res;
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

        const galleryKey = sha256('g'.repeat(64));
        const finalize = async (optIn=false) => (await one('select kiosk_finalize_session($1,$2,$3,$4,$5,$6,$7,$8) as res',
            [tokA, sess1, '#ffffff', 'Phase 5', galleryKey, true, false, optIn])).res;
        const social = async (site=branchDemo.id) =>
            (await one('select list_media_photos($1) as photos',[site])).photos;
        const accessPhoto = async id => (await one('select get_social_photo($1,$2) as f',[branchDemo.id,id])).f;
        const consent = async (key,withdraw) => (await one('select gallery_social_consent($1,$2) as result',[key,withdraw])).result;
        assert.equal((await finalize()).print_job, null);
        await db.exec('reset role');
        await db.query('update booths set ink_percent_per_copy=1 where id=$1', [boothA.id]);
        await asUser('service_role');
        // Upload all 5 valid slots for sess1
        for (const slot of ['shot_1', 'shot_2', 'shot_3', 'shot_4', 'final']) {
            const h = slot === 'shot_1' ? hashA : sha256(slot);
            assert.equal((await one('select kiosk_confirm_media_upload($1,$2,$3,$4,$5,$6) as res', [tokA, sess1, slot, 'image/png', 2048, h])).res.ok, true);
        }
        // A faulty printer must not block photo delivery. Roll back to test the success case too.
        await db.exec('reset role; begin');
        await db.query("update booth_devices set status='faulty' where id=$1", [prn.device_id]);
        await asUser('service_role');
        const faulty = await finalize();
        assert.equal(faulty.link_issued, true);
        assert.equal(faulty.print_job.status, 'failed');
        await finalize(true); // A replay may not turn a private delivery into a shared photo.
        await asUser('authenticated',mediaId);
        assert.deepEqual(await social(),[]);
        await db.exec('reset role');
        assert.equal((await one('select paper_remaining from booths where id=$1', [boothA.id])).paper_remaining, 100);
        await db.exec('rollback');
        await asUser('service_role');
        // A collection that predates the feature must stay private even on recovery.
        await db.exec('reset role; begin; update photo_collections set social_decision_pending=false');
        await asUser('service_role');
        assert.equal((await finalize(true)).complete,true);
        await asUser('authenticated',mediaId);
        assert.deepEqual(await social(),[]);
        await db.exec('rollback');
        await asUser('service_role');
        const fin1 = await finalize(true);
        assert.equal(fin1.complete, true);
        assert.equal(fin1.print_job.status, 'printed');
        assert.equal(fin1.print_job.simulated, true);
        assert.equal((await finalize()).print_job.printed_copies, 2);
        assert.equal((await consent(galleryKey,false)).active,true);
        assert.equal((await consent(sha256('bad'),true)).ok,false);
        await asUser('authenticated',staffId);
        await assert.rejects(social(),{code:'42501'});
        await asUser('authenticated',mediaId);
        const shared = await social();
        assert.equal(shared.length,1);
        const sharedId = shared[0].id;
        assert.deepEqual(Object.keys(shared[0]).sort(),['agreed_at','expires_at','id','placements']);
        assert.equal((await accessPhoto(sharedId)).object_path,fin1.collection_id+'/0');
        assert.deepEqual(await accessPhoto(fin1.collection_id),{});
        await assert.rejects(social(branchHd.id),{code:'42501'});
        await assert.rejects(consent(galleryKey,true),{code:'42501'});
        await assert.rejects(db.query('select * from social_photo_consents'),{code:'42501'});
        const pick = (flag, folder=null, ids=[sharedId]) =>
            db.query('select set_media_photos($1,$2,$3,$4)',[branchDemo.id,folder,ids,flag]);
        const dest = (await one('select upsert_media_folder($1,null,null,$2,null) as res',[branchDemo.id,'Social'])).res.folder_id;
        await assert.rejects(pick(true,branchHd.id),/Invalid media folder/);
        await assert.rejects(pick(true,dest,[sharedId,fin1.collection_id]),/Social photo unavailable/);
        assert.deepEqual((await social())[0].placements,[]);
        await pick(true,dest);
        await pick(true,dest);
        await pick(true);
        assert.equal((await social())[0].placements.length,2);
        await pick(false);
        assert.deepEqual((await social())[0].placements.map(p=>p.folder),[dest]);
        await assert.rejects(db.query('select * from media_photo_folders'),{code:'42501'});
        await asUser('authenticated',otherOwnerId);
        assert.deepEqual(await social(branchHd.id),[]);
        await assert.rejects(accessPhoto(sharedId),{code:'42501'});
        await db.exec('reset role; begin');
        await db.query('delete from download_links where collection_id=$1',[fin1.collection_id]);
        await db.query("update photo_collections set first_completed_at=now()-interval '8 days',expires_at=now()-interval '1 day' where id=$1",[fin1.collection_id]);
        await asUser('authenticated',mediaId);
        assert.deepEqual(await social(),[]);
        assert.deepEqual(await accessPhoto(sharedId),{});
        await db.exec('rollback');
        await asUser('service_role');
        assert.equal((await consent(galleryKey,true)).active,false);
        await finalize(true);
        assert.equal((await consent(galleryKey,false)).active,false);
        await asUser('authenticated',mediaId);
        assert.deepEqual(await social(),[]);
        assert.deepEqual(await accessPhoto(sharedId),{});
        await assert.rejects(pick(true),/Social photo unavailable/);
        const inventory = async () => {
            await db.exec('reset role');
            const row = await one('select paper_remaining, ink_remaining_percent from booths where id=$1', [boothA.id]);
            await asUser('authenticated', staffId);
            return [row.paper_remaining, row.ink_remaining_percent];
        };
        assert.deepEqual(await inventory(), [98,78]);
        const jobs = (await one('select list_branch_print_jobs($1) as res', [branchDemo.id])).res;
        assert.equal(jobs.length, 1);
        assert.equal(jobs[0].simulated, true);
        const pjId = jobs[0].id;
        const report = async (id, good, waste, reason) => (await one(
            'select report_print_issue($1,$2,$3,$4,$5) as res', [branchDemo.id,id,good,waste,reason])).res;
        const reprint = async (key, note='In bù') => (await one(
            'select request_reprint($1,$2,$3,$4,$5) as res',[branchDemo.id,jobs[0].session_id,1,note,key.repeat(32)])).res;
        await asUser('authenticated', otherOwnerId);
        await assert.rejects(report(pjId,1,0,'Thiếu'), {code:'42501'});
        await assert.rejects(reprint('a'), {code:'42501'});
        await asUser('authenticated', staffId);
        await assert.rejects(report(pjId,1,2,'Sai'), /invalid_print_issue/);
        await assert.rejects(report(pjId,1,0,' '), /invalid_print_issue/);
        await assert.rejects(reprint('a',''), /invalid_reprint/);
        assert.equal((await report(pjId,1,0,'Thiếu một bản')).status,'partial');
        assert.equal((await report(pjId,1,0,'Thiếu một bản')).idempotent,true);
        await assert.rejects(report(pjId,0,0,'Khác'), /print_issue_locked/);
        await asUser('service_role');
        assert.equal((await finalize()).print_job.status,'partial');
        assert.deepEqual(await inventory(), [99,79]);
        const replacement = await reprint('a');
        assert.equal(replacement.status,'printed');
        assert.equal((await reprint('a')).print_job_id,replacement.print_job_id);
        assert.deepEqual(await inventory(), [98,78]);
        assert.equal((await report(replacement.print_job_id,0,1,'Hỏng giấy')).status,'failed');
        assert.deepEqual(await inventory(), [98,78]);
        await db.exec('reset role; begin');
        await db.query('update booths set paper_remaining=0 where id=$1', [boothA.id]);
        await asUser('authenticated', staffId);
        assert.equal((await reprint('b')).status,'failed');
        assert.deepEqual(await inventory(), [0,78]);
        await db.exec('rollback');
        await asUser('authenticated', staffId);
        assert.equal((await reprint('c')).status,'printed');
        assert.deepEqual(await inventory(), [97,77]);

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

        // Unified readiness checks: retired printer / missing camera blocks ready & kiosk_create_order; unpaid retry blocked; paid IPN preserved with anomaly!
        await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9)', [branchDemo.id, prn.device_id, boothA.id, 'PRN-01', 'DNP', 'printer', null, 'retired', 'Ngừng sử dụng']);
        await asUser('service_role');
        assert.equal((await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR5-003', 'REF5-003', 15])).res.error, 'booth_device_unavailable');
        await asUser('authenticated', ownerId);
        await assert.rejects(db.query('select set_booth_operational_status($1,$2,$3)', [branchDemo.id, boothA.id, 'ready']), /ready conditions/);
        // Add replacement ready printer -> create unpaid order -> mark replacement printer faulty -> verify retry blocked & late IPN records payment without a session.
        const prn2 = (await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9) as res', [
            branchDemo.id, null, boothA.id, 'PRN-02', 'DNP DS-RX1HS #2', 'printer', 'SN-PRN-02', 'ready', 'Máy mới'
        ])).res;
        await asUser('service_role');
        const ordLate = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res', [tokA, 'classic', 'STRIP_4', 2, 'PR5-LATE', 'REF5-LATE', 15])).res;
        assert.equal(ordLate.ok, true);
        await asUser('authenticated', techId);
        await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9)', [branchDemo.id, prn2.device_id, boothA.id, 'PRN-02', 'DNP', 'printer', null, 'faulty', 'Lỗi nhiệt']);
        await asUser('service_role');
        assert.equal((await one('select kiosk_retry_payment($1,$2,$3,$4) as res', [tokA, 'PR5-LATE', 'REF5-LATE-2', 15])).res.error, 'booth_device_unavailable');
        const ipnLate = (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res', ['REF5-LATE', 'VNP5LATE', ordLate.amount_vnd, 'TMN', '00', '00', 'NCB', '20261211120500'])).res;
        assert.equal(ipnLate.rsp_code, '00');
        assert.equal(ipnLate.session_code,null);
        assert.equal(ipnLate.booth_not_ready_reason, 'booth_device_unavailable');
        await asUser('authenticated', techId);
        await one('select upsert_booth_device($1,$2,$3,$4,$5,$6,$7,$8,$9)', [branchDemo.id, prn2.device_id, boothA.id, 'PRN-02', 'DNP', 'printer', null, 'ready', 'OK']);
        // TT_024: QR issued while ready, then maintenance before the payment callback.
        const orderFor = async code => {
            await asUser('service_role');
            const result = (await one('select kiosk_create_order($1,$2,$3,$4::smallint,$5,$6,$7) as res',
                [tokA,'classic','STRIP_4',2,code,'REF-'+code,15])).res;
            assert.ok(result.ok,JSON.stringify(result));
            return result;
        };
        const payFor = async order => {
            await asUser('service_role');
            return (await one('select process_vnpay_ipn($1,$2,$3,$4,$5,$6,$7,$8) as res',
                ['REF-'+order.order_code,'VNP-'+order.order_code,order.amount_vnd,'TMN','00','00','NCB','20261211120600'])).res;
        };
        const paused = await orderFor('PR5-PAUSED');
        await asUser('authenticated',techId);
        await inspect('maintenance',90);
        const held=await payFor(paused);
        assert.equal(held.rsp_code,'00');
        assert.equal(held.session_code,null);
        assert.equal(held.booth_ready_on_paid,false);
        assert.equal(held.booth_not_ready_reason,'booth_unavailable');
        const paidStatus = (await one('select kiosk_get_order_status($1,$2) as res',[tokA,paused.order_code])).res;
        assert.equal(paidStatus.order_status,'paid');
        assert.equal(paidStatus.attempt.status,'paid');
        assert.equal(paidStatus.session,null);
        assert.equal(paidStatus.reconciliation_required,true);
        await asUser('authenticated',techId);
        await inspect('ready',90);
        assert.equal((await payFor(paused)).rsp_code,'02');
        const retried = (await one('select kiosk_retry_payment($1,$2,$3,$4) as res',[tokA,paused.order_code,'REF-REDO',15])).res;
        assert.equal(retried.already_paid,true);
        assert.equal(retried.session_code,null);
        await db.exec('reset role');
        assert.equal((await one("select count(*)::int as n from payment_anomalies where merchant_reference='REF-PR5-PAUSED' and anomaly_type='booth_unavailable_on_paid'")).n,1);
        // A separate ready order still grants a session. Reprint needs a stored final photo.
        const fresh=await payFor(await orderFor('PR5-FRESH'));
        assert.ok(fresh.session_code);
        // New session without stored final photo MUST be rejected from create_reprint_job!
        await asUser('authenticated', staffId);
        const lateSessRow = await one("select id from public.photo_sessions where code = $1", [fresh.session_code]);
        assert.ok(lateSessRow); // Branch staff may read session metadata for their own booth.
        await asUser('authenticated', otherOwnerId);
        assert.equal(await one("select id from public.photo_sessions where code = $1", [fresh.session_code]), undefined);
        await db.exec('reset role');
        const lateSessId = (await one("select id from public.photo_sessions where code = $1", [fresh.session_code])).id;
        await asUser('authenticated', staffId);
        await assert.rejects(db.query('select request_reprint($1,$2,$3,$4,$5)', [branchDemo.id, lateSessId, 1, 'Chưa chụp','d'.repeat(32)]), /Valid stored final photo/);
        // Cancel fresh session so booth becomes idle for subsequent tests if needed
        await asUser('authenticated', ownerId);
        await db.query('select release_booth_session($1,$2)', [branchDemo.id, boothA.id]);

        // 5. Inventory RBAC split (Owner global catalog vs Manager branch config), sign rules, staff guard, supply conversion & branch idempotency!
        await asUser('authenticated', managerId);
        await assert.rejects(
            db.query('select upsert_inventory_item($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)', [
                branchDemo.id, null, 'VT-HACK', 'Hack', 'consumable', '', 'cuộn', '', 'quantity', 5, 10, true, 'paper', 200
            ]),
            { code: '42501' }
        );
        await asUser('authenticated', ownerId);
        const paperItem = (await one('select upsert_inventory_item($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) as res', [
            branchDemo.id, null, 'VT-PAPER-1015', 'Giấy in 10x15', 'consumable', 'Giấy ảnh', 'cuộn', '200 tờ/cuộn', 'quantity', 5, 10, true, 'paper', 200
        ])).res;
        const inkItem = (await one('select upsert_inventory_item($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) as res', [
            branchDemo.id, null, 'VT-INK-01', 'Mực nhiệt DNP', 'consumable', 'Mực in', 'hộp', '100%', 'quantity', 2, 5, true, 'ink', 100
        ])).res;
        const accItem = (await one('select upsert_inventory_item($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) as res', [
            branchDemo.id, null, 'PK-GLASS-01', 'Kính trái tim', 'accessory', 'Phụ kiện', 'chiếc', 'Nhựa', 'unit', 2, 4, true, 'accessory', null
        ])).res;

        // Manager attaches global paper item to newBr without modifying inventory_items
        await asUser('authenticated', otherOwnerId);
        await assert.rejects(db.query('select upsert_branch_inventory_config($1,$2,$3,$4)', [branchDemo.id, paperItem.item_id, 4, 2]), { code: '42501' });
        await asUser('authenticated', managerId);
        const branchCfg = (await one('select upsert_branch_inventory_config($1,$2,$3,$4) as res', [branchDemo.id, paperItem.item_id, 5, 0])).res;
        assert.equal(branchCfg.ok, true);
        assert.equal(branchCfg.minimum_quantity, 5);

        // Staff DENIED receipt, stocktake, adjustment; Staff usage with positive delta REJECTED; damaged consistency enforced!
        await asUser('authenticated', staffId);
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'receipt', 5, 0, 'Nhập kho']), { code: '42501' });
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'stocktake', 5, 0, 'Tự tăng kiểm kê']), { code: '42501' });
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'usage', 5, 0, 'Usage dương lén']), /Usage must decrease/);
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'damaged', 0, 1, 'Hỏng không trừ tồn']), /Damaged record must convert/);

        // Over-withdrawal blocked
        await assert.rejects(db.query('select record_stock_movement($1,$2,$3,$4,$5,$6)', [branchDemo.id, paperItem.item_id, 'usage', -20, 0, 'Xuất lố']), /insufficient_stock/);

        // Withdraw 6 rolls -> stock becomes 4 <= min 5 -> is_low true! Same key+payload is idempotent; same key+DIFFERENT payload fails!
        const mv1 = (await one('select record_stock_movement($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, paperItem.item_id, 'usage', -6, 0, 'Xuất dùng cuối tuần', 'idemp-1'])).res;
        assert.equal(mv1.quantity_after, 4);
        assert.equal(mv1.is_low, true);
        assert.equal((await one('select record_stock_movement($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, paperItem.item_id, 'usage', -6, 0, 'Xuất dùng cuối tuần', 'idemp-1'])).res.idempotent, true);
        await assert.rejects(
            db.query('select record_stock_movement($1,$2,$3,$4,$5,$6,$7)', [branchDemo.id, paperItem.item_id, 'usage', -1, 0, 'Khác payload cùng key', 'idemp-1']),
            /idempotency_key_conflict/
        );
        // Same key allowed on DIFFERENT branch!
        await asUser('authenticated', otherOwnerId);
        await db.query('select upsert_branch_inventory_config($1,$2,$3,$4)', [branchHd.id, paperItem.item_id, 2, 10]);
        const mvHd = (await one('select record_stock_movement($1,$2,$3,$4,$5,$6,$7) as res', [branchHd.id, paperItem.item_id, 'usage', -2, 0, 'HD dùng key trùng tên', 'idemp-1'])).res;
        assert.equal(mvHd.quantity_after, 8);

        // Damaged record decreases usable by 1 and increases damaged by 1 -> usable 4 -> 3!
        await asUser('authenticated', staffId);
        const dmgRes = (await one('select record_stock_movement($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, paperItem.item_id, 'damaged', -1, 1, 'Cuộn bị ẩm', 'idemp-dmg'])).res;
        assert.equal(dmgRes.quantity_after, 3);
        assert.equal(dmgRes.damaged_quantity, 1);

        // Accessory unit tracking
        const au1 = (await one('select upsert_accessory_unit($1,$2,$3,$4,$5,$6,$7) as res', [branchDemo.id, null, accItem.item_id, 'PK-GL-001', 'available', 'Mới', null])).res;
        assert.equal(au1.ok, true);

        // Immutable stock_movements blocks UPDATE/DELETE even at table level
        await db.exec('reset role');
        await assert.rejects(db.query('delete from public.stock_movements'), /immutable/);
        await assert.rejects(db.query('update public.stock_movements set delta = 999'), /immutable/);

        // Technician load_booth_supplies: rejects ink->paper mismatch & wrong conversion ratio, enforces idempotency!
        await asUser('authenticated', techId);
        await assert.rejects(
            db.query('select load_booth_supplies($1,$2,$3,$4,$5,$6,$7,$8)', [branchDemo.id, boothA.id, inkItem.item_id, 1, 'paper', 200, 'Nhầm mực vào giấy', 'load-bad-1']),
            /supply kind/
        );
        await assert.rejects(
            db.query('select load_booth_supplies($1,$2,$3,$4,$5,$6,$7,$8)', [branchDemo.id, boothA.id, paperItem.item_id, 1, 'paper', 150, 'Sai quy đổi 200', 'load-bad-2']),
            /conversion ratio/
        );
        const loadRes = (await one('select load_booth_supplies($1,$2,$3,$4,$5,$6,$7,$8) as res', [
            branchDemo.id, boothA.id, paperItem.item_id, 1, 'paper', 200, 'Thay cuộn giấy mới', 'load-idemp-1'
        ])).res;
        assert.equal(loadRes.warehouse_quantity_after, 2);
        assert.equal(loadRes.booth_paper_remaining, 290);
        // Replay with same key returns idempotent without double-deducting!
        const loadReplay = (await one('select load_booth_supplies($1,$2,$3,$4,$5,$6,$7,$8) as res', [
            branchDemo.id, boothA.id, paperItem.item_id, 1, 'paper', 200, 'Thay cuộn giấy mới', 'load-idemp-1'
        ])).res;
        assert.equal(loadReplay.idempotent, true);
        assert.equal(loadReplay.warehouse_quantity_after, 2);
        assert.equal(loadReplay.booth_paper_remaining, 290);

        // 6. Media Library RBAC, two-phase prepare/delete/cleanup & isolation from customer-photos!
        // Staff & Technician DENIED Media RPCs!
        await asUser('authenticated', staffId);
        await assert.rejects(db.query('select list_media_library($1)', [branchDemo.id]), { code: '42501' });
        await asUser('authenticated', techId);
        await assert.rejects(db.query('select list_media_library($1)', [branchDemo.id]), { code: '42501' });

        // Media ALLOWED Media Library CRUD (except delete/cleanup delete_failed), DENIED customer photos!
        await asUser('authenticated', mediaId);
        await assert.rejects(db.query('select search_customer_collections($1)', [branchDemo.id]), { code: '42501' });
        await assert.rejects(db.query('select list_media_cleanup_jobs($1)', [branchDemo.id]), { code: '42501' });

        const folder = (await one('select upsert_media_folder($1,$2,$3,$4,$5) as res', [branchDemo.id, null, null, 'Khung Noel 2026', 'Template mùa đông'])).res;
        const assetPath = `${branchDemo.id}/00000000-0000-4000-8000-000000000777.png`;
        assert.equal((await one('select prepare_media_asset_upload($1,$2,$3,$4,$5) as res', [branchDemo.id, folder.folder_id, 'Noel Frame', 'frame', assetPath])).res.ok, true);
        const asset = (await one('select create_media_asset($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) as res', [
            branchDemo.id, folder.folder_id, 'Noel Frame', 'frame', 'Khung viền đỏ', 'noel.png', 'image/png', 4096, sha256('noel'), assetPath
        ])).res;
        assert.equal(asset.ok, true);

        // Cross-branch & delete denied for Media
        await assert.rejects(db.query('select list_media_library($1)', [branchHd.id]), { code: '42501' });
        await assert.rejects(db.query('select begin_delete_media_asset($1,$2)', [branchDemo.id, asset.asset_id]), { code: '42501' });

        // Locked account denied!
        await db.exec('reset role');
        await db.query('insert into public.employee_accounts (user_id, locked) values ($1, true) on conflict (user_id) do update set locked = true', [mediaId]);
        await asUser('authenticated', mediaId);
        await assert.rejects(db.query('select list_media_library($1)', [branchDemo.id]), { code: '42501' });

        // Owner runs two-phase delete: begin -> simulated storage fail -> cleanup job listed -> download blocked -> finalize resolves cleanup job!
        await asUser('authenticated', ownerId);
        const beg = (await one('select begin_delete_media_asset($1,$2) as res', [branchDemo.id, asset.asset_id])).res;
        assert.equal(beg.object_path, assetPath);
        await assert.rejects(db.query('select get_media_asset_download($1,$2)', [branchDemo.id, asset.asset_id]), /pending deletion/);
        await db.query('select record_media_cleanup_failure($1,$2,$3,$4,$5)', [branchDemo.id, asset.asset_id, assetPath, 'delete_failed', 'Timeout']);
        const jobsPending = (await one('select list_media_cleanup_jobs($1) as res', [branchDemo.id])).res;
        assert.equal(jobsPending.length, 1);
        const finDel = (await one('select finalize_delete_media_asset($1,$2) as res', [branchDemo.id, asset.asset_id])).res;
        assert.equal(finDel.object_path, assetPath);
        assert.equal((await one('select list_media_cleanup_jobs($1) as res', [branchDemo.id])).res.length, 0);

        console.log('PASS Phase 5 DB (PGlite sequential): branches/booths/devices, UC04 lifecycle + order preservation, atomic inventory/immutability, print deduction, Media Library RBAC & Phase 4 upload claim');
    } finally {
        await db.close();
    }
}

run().catch((err) => {
    console.error(err);
    process.exitCode = 1;
});
