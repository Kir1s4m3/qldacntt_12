const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');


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
        await db.exec(readSql('migrations/005_phase5_hardening.sql'));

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

            insert into branches (code, name) values ('HD', 'CÆ¡ sá»Ÿ HÃ  ÄÃ´ng');
            insert into branch_memberships (user_id, branch_id, role, photo_support)
            select '${otherOwnerId}'::uuid, id, 'owner', true from branches where code = 'HD';
        `);

        const branchDemo = await one("select id from branches where code='DEMO'");
        const branchHd = await one("select id from branches where code='HD'");
        await db.exec(readSql('migrations/006_phase6_workforce.sql'));
        await db.exec(readSql('migrations/007_phase7_finance.sql'));
        const site=branchDemo.id, other=branchHd.id;
        await asUser('authenticated',managerId);
        await db.query("select close_revenue($1,'2019-12-31T01:00Z','2019-12-31T09:00Z',1000,'Ghi chú cũ')",[site]);
        await db.exec('reset role');
        await db.exec(readSql('migrations/011_shift_reconciliation.sql'));
        await db.exec(readSql('migrations/012_revenue_controls.sql'));
        await db.exec(readSql('migrations/013_close_paid_transactions.sql'));
        await asUser('authenticated',managerId);
        const legacy=(await one("select finance_report($1,'2019-12-31T01:00Z','2019-12-31T09:00Z') as value",[site])).value.closures[0];
        assert.equal(legacy.declared_vnd,1000);
        assert.equal(legacy.note,'Ghi chú cũ');
        assert.equal(legacy.vnpay_total_vnd,null);
        await db.exec('reset role');
        await db.query("insert into branch_memberships(user_id,branch_id,role) values ($1,$2,'staff')",[staffId,other]);
        await db.exec(`insert into service_orders(code,branch_id,booth_id,package_id,amount_vnd,print_copies)
            select 'F67', b.branch_id,b.id,p.id,1500,1 from booths b cross join packages p where b.code='K02' limit 1;
            insert into payment_attempts(order_id,merchant_reference,amount_vnd,status,paid_at)
            select id,'F67-paid',1500,'paid','2020-01-03T07:00:00Z' from service_orders where code='F67';
            insert into payment_attempts(order_id,merchant_reference,amount_vnd,status)
            select id,'F67-failed',1500,'failed' from service_orders where code='F67'`);
        await asUser('authenticated',managerId);
        const schedule="select schedule_shift($1,$2,'2020-01-03T01:00Z','2020-01-03T09:00Z')";
        await db.query(schedule,[site,staffId]);
        await asUser('authenticated',otherOwnerId);
        await assert.rejects(db.query(schedule,[other,staffId]),/overlap/i);
        await asUser('authenticated',managerId);
        await db.query("select assign_salary_policy($1,$2,'2020-01-01',1000,100,'KPI',200)",[site,staffId]);
        await db.exec("reset role; insert into attendance select id,starts_at,ends_at from staff_shifts");
        await asUser('authenticated',managerId);
        await db.query("select prepare_payroll($1,$2,'2020-01-01','2020-01-31',true)",[site,staffId]);
        const summary=async()=> (await one('select workforce_summary($1) as value',[site])).value;
        const entry=(await summary()).payroll[0];
        assert.equal(Number(entry.hours),8);
        await assert.rejects(db.query("select review_payroll($1,$2,true,'')",[site,entry.id]),/Access denied/);
        await asUser('authenticated',ownerId);
        await db.query("select review_payroll($1,$2,true,'')",[site,entry.id]);
        await assert.rejects(db.query("select prepare_payroll($1,$2,'2020-01-01','2020-01-31',false)",[site,staffId]),/frozen/);
        await asUser('authenticated',staffId);
        assert.equal((await summary()).payroll[0].status,'approved');
        const report=(await one("select finance_report($1,'2020-01-03T01:00Z','2020-01-03T09:00Z') as value",[site])).value;
        assert.equal(report.total,1500); assert.equal(report.count,1);
        assert.equal(report.can_close,true);
        assert.equal(report.issues.length,0);
        const close="select close_revenue($1,'2020-01-03T01:00Z','2020-01-03T09:00Z',$2,$3)";
        const history=async()=> (await one("select finance_report($1,'2020-01-03T01:00Z','2020-01-03T09:00Z') as value",[site])).value;
        await assert.rejects(db.query("select close_revenue($1,'2020-01-03T02:00Z','2020-01-03T09:00Z',1500,1)",[site]),/Shift not assigned/);
        const combined = "select managed_revenue_report($1,'2020-01-03T01:00Z','2020-01-03T09:00Z') as value";
        await assert.rejects(db.query(combined,[site]),{code:'42501'});
        await assert.rejects(db.query(close,[site,0,0]),/Revenue report changed/);
        await assert.rejects(db.query(close,[site,1500,2]),/Revenue report changed/);
        assert.equal((await history()).closures.length,0);
        await db.query(close,[site,1500,1]);
        const closed=(await history()).closures[0];
        assert.equal(closed.transaction_count,1);
        assert.equal(closed.paid_total_vnd,1500);
        assert.equal(closed.declared_vnd,null);
        assert.equal(closed.closed_by,staffId);
        assert.ok(closed.closed_at);
        assert.equal(closed.unrecorded_vnd,0);
        await assert.rejects(db.query(close,[site,1500,1]),/overlap/);
        const review='select reconcile_revenue($1,$2,$3,$4)';
        await assert.rejects(db.query(review,[site,closed.id,1500,'']),{code:'42501'});
        await asUser('authenticated',otherOwnerId);
        await assert.rejects(db.query(review,[other,closed.id,1500,'']),{code:'42501'});
        await asUser('authenticated',managerId);
        await assert.rejects(db.query(review,[site,closed.id,1300,'  ']),/reason required/);
        await db.query(review,[site,closed.id,1300,'Sai số tiền']);
        assert.equal((await history()).closures[0].review_reason,'Sai số tiền');
        await assert.rejects(db.query(review,[site,closed.id,1500,'']),/Already reconciled/);
        await db.exec('reset role');
        await db.query("insert into payment_anomalies(branch_id,merchant_reference,anomaly_type,recorded_at) values ($1,'A-1','duplicate_paid_attempt','2020-01-04T04:00Z')",[site]);
        await asUser('authenticated',ownerId);
        const nextDay=close.replaceAll('2020-01-03','2020-01-04');
        await db.query(nextDay,[site,0,0]);
        const after=(await one("select finance_report($1,'2020-01-04T01:00Z','2020-01-04T09:00Z') as value",[site])).value;
        assert.equal(after.issues[0].reference,'A-1');
        assert.equal(after.closures[0].note,null);
        await db.query(review,[site,after.closures[0].id,0,'']);
        assert.equal((await one(combined,[site])).value.branches.length,1);
        await db.exec('reset role');
        await db.query("insert into branch_memberships (user_id,branch_id,role) values ($1,$2,'manager')",[ownerId,other]);
        await db.query("insert into booths(branch_id,code) values ($1,'HD01')",[other]);
        await db.exec(`insert into service_orders(code,branch_id,booth_id,package_id,amount_vnd,print_copies)
            select 'F67B',b.branch_id,b.id,p.id,70000,2 from booths b cross join packages p where b.code='HD01' limit 1;
            insert into payment_attempts(order_id,merchant_reference,amount_vnd,status,paid_at)
            select id,'F67B-paid',70000,'paid','2020-01-03T07:00:00Z' from service_orders where code='F67B'`);
        await asUser('authenticated',ownerId);
        const all=(await one(combined,[site])).value;
        assert.equal(all.total,71500);
        assert.equal(all.count,2);
        assert.deepEqual(all.branches.map(b=>b.total).sort((a,b)=>a-b),[1500,70000]);
        assert.equal(all.total,all.branches.reduce((v,b)=>v+b.total,0));
        const empty=(await one(combined.replaceAll('2020-01-03','2020-01-05'),[site])).value;
        assert.equal(empty.total,0);
        assert.equal(empty.branches.length,2);
        await db.query(close,[other,70000,1]);
        await db.exec('reset role');
        await db.query('update branch_memberships set locked=true where user_id=$1 and branch_id=$2',[ownerId,other]);
        await asUser('authenticated',ownerId);
        assert.equal((await one(combined,[site])).value.total,1500);
        await asUser('authenticated',managerId);
        await db.query("select schedule_shift($1,$2,now()-interval '1 hour',now()+interval '1 hour')",[site,staffId]);
        await asUser('authenticated',staffId);
        const shift=(await summary()).shifts.find(s=>s.mine && !s.clock_in);
        await db.query("select clock_shift($1,$2,false)",[site,shift.id]);
        await db.query("select clock_shift($1,$2,true)",[site,shift.id]);
        await assert.rejects(db.query("select clock_shift($1,$2,true)",[site,shift.id]),/open attendance/i);
        console.log('PASS Phase 6/7 workforce, payroll, finance and branch permissions');
    } finally { await db.close(); }
}
run().catch(error=>{ console.error(error.message); process.exitCode=1; });
