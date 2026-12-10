// Isolated PostgreSQL instance. The platform fixtures model Supabase roles and schemas only.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');

async function run() {
    const db = new PGlite();
    const sql = (name) => fs.readFileSync(path.join(__dirname, '../database', name + '.sql'), 'utf8');
    const one = async (query) => (await db.query(query)).rows[0];
    try {
        await db.exec(`
            create role anon; create role authenticated;
            create schema auth; create table auth.users (id uuid primary key, email text unique);
            create function auth.uid() returns uuid language sql as
            'select current_setting(''request.jwt.claim.sub'', true)::uuid';
            grant usage on schema auth to authenticated;
            create schema storage; create table storage.buckets (id text primary key, name text, public boolean);
            create table storage.objects (bucket_id text);
            alter table storage.objects enable row level security;
            grant usage on schema storage to anon, authenticated;
            grant select, insert on storage.objects to anon, authenticated;
            create policy broad_fixture on storage.objects for all using (true) with check (true);
        `);
        await db.exec(sql('schema'));
        for (let i = 0; i < 2; i++) {
            await db.exec(sql('rls'));
            await db.exec(sql('seed'));
        }
        assert.equal((await one('select count(*) from packages')).count, 2);
        assert.equal((await one(`select count(*) from pg_class
            where relnamespace='public'::regnamespace and relkind='r' and not relrowsecurity`)).count, 0);
        await db.exec(`
            insert into service_orders(code, branch_id, booth_id, package_id, amount_vnd, print_copies)
            select p.code, b.branch_id, b.id, p.id, p.price_vnd, 3 from booths b cross join packages p;
            insert into photo_sessions(code, branch_id, booth_id, order_id)
            select code, branch_id, booth_id, id from service_orders;
        `);
        const setStored = `update media_files set state='stored', mime_type='image/jpeg',
            sha256=repeat('a',64), byte_size=20, verified_at=now()`;
        const grouped = 'select p.* from collection_progress p join photo_sessions s on s.id=p.session_id';
        const standard = grouped + " where s.code='DEMO_STANDARD'";
        assert.equal((await one(standard)).required_files, 5);
        assert.equal((await one(grouped + " where s.code='DEMO_FINAL'")).required_files, 1);
        await db.exec(setStored + ' where position > 0');
        assert.equal((await one(standard)).stored_files, 4);
        assert.deepEqual((await one(standard)).missing_slots, ['final']);
        await db.exec(setStored);
        const completed = await one(standard);
        assert.equal(completed.status, 'complete');
        assert.equal(+completed.expires_at - +completed.first_completed_at, 7 * 86400000);
        await db.exec("update media_files set state='missing' where position=0");
        assert.equal((await one(standard)).status, 'needs_attention');
        await db.exec(setStored);
        assert.deepEqual((await one(standard)).expires_at, completed.expires_at);
        await db.exec("insert into print_jobs(session_id,kind) select id,'initial' from photo_sessions");
        await assert.rejects(db.exec("insert into print_jobs(session_id,kind) select id,'initial' from photo_sessions"), {code:'23505'});
        await db.exec(`
            insert into download_links(collection_id,token_hash,expires_at)
            select id, repeat('a',64), expires_at from photo_collections limit 1;
        `);
        await assert.rejects(db.exec("insert into download_links(collection_id,token_hash,expires_at) select collection_id, repeat('b',64), expires_at from download_links"), {code:'23505'});
        await db.exec("update download_links set revoked_at=now()");
        await assert.rejects(db.exec("insert into download_links(collection_id,token_hash,expires_at) select collection_id, repeat('b',64), expires_at+interval '1 day' from download_links"), {code:'23503'});
        await db.exec(`
            insert into auth.users values ('00000000-0000-4000-8000-000000000001');
            insert into branch_memberships select u.id,b.id,'staff',false from auth.users u cross join branches b;
            insert into branches (code,name) values ('OTHER','Other');
            insert into booths (branch_id,code) select id,'K03' from branches where code='OTHER';
            insert into storage.objects values ('customer-photos'),('unrelated');
            set role authenticated;
            set request.jwt.claim.sub='00000000-0000-4000-8000-000000000001';
        `);
        assert.equal((await one('select count(*) from branches')).count, 1);
        assert.equal((await one('select count(*) from booths')).count, 1);
        assert.equal((await one('select code from branches')).code, 'DEMO');
        await assert.rejects(db.exec('update branch_memberships set photo_support=true'), {code:'42501'});
        const assign = "select manage_branch_account((select id from branches limit 1),'fixture@example.invalid','media',false)";
        await assert.rejects(db.exec(assign), {code:'42501'});
        await db.exec("reset role; update branch_memberships set role='owner'; insert into auth.users values ('00000000-0000-4000-8000-000000000002','fixture@example.invalid'); set role authenticated");
        await db.exec(assign);
        assert.equal((await one("select count(*) from branch_accounts((select id from branches limit 1))")).count, 2);
        await db.exec("select set_employee_lock('fixture@example.invalid',true)");
        await db.exec("reset role; set request.jwt.claim.sub='00000000-0000-4000-8000-000000000002'; set role authenticated");
        assert.equal((await one('select count(*) from branches')).count, 0);
        await db.exec("reset role; set request.jwt.claim.sub='00000000-0000-4000-8000-000000000001'; set role authenticated; select set_employee_lock('fixture@example.invalid',false)");
        await db.exec(`reset role;
            insert into media_assets(branch_id,name,asset_kind,bucket,object_path)
            select id,'Fixture','frame','catalogue',code from branches;
            insert into booth_incidents(booth_id,opened_by,summary)
            select id,'00000000-0000-4000-8000-000000000001','Fixture' from booths;
            set request.jwt.claim.sub='00000000-0000-4000-8000-000000000002'`);
        for (const [role, media, incidents] of [
            ['staff',0,0], ['technician',0,1], ['media',1,0], ['manager',1,1], ['owner',1,1]
        ]) {
            await db.query("update branch_memberships set role=$1 where user_id=auth.uid()", [role]);
            await db.exec('set role authenticated');
            assert.equal((await one('select count(*) from media_assets')).count,media);
            assert.equal((await one('select count(*) from booth_incidents')).count,incidents);
            await db.exec('reset role');
        }
        await db.exec("update branch_memberships set role='media' where user_id=auth.uid(); set request.jwt.claim.sub='00000000-0000-4000-8000-000000000001'");
        await db.exec("reset role; insert into employee_accounts select user_id,true from branch_memberships where role='owner'; set role authenticated");
        assert.equal((await one('select count(*) from branches')).count, 0);
        await assert.rejects(db.exec(assign), {code:'42501'});
        for (const role of ['authenticated','anon']) {
            await db.exec('reset role; set role ' + role);
            await assert.rejects(db.query('select * from media_files'), {code:'42501'});
            await assert.rejects(db.query('select * from download_links'), {code:'42501'});
            assert.equal((await one('select count(*) from storage.objects')).count, 1);
            assert.equal((await one('select bucket_id from storage.objects')).bucket_id, 'unrelated');
            await assert.rejects(db.exec("insert into storage.objects values ('customer-photos')"), {code:'42501'});
        }
        console.log('PASS schema, repeatable RLS/seed, entitlement slots, recovery, expiry, links, printing, branch and storage isolation');
    } finally {
        await db.close();
    }
}
run().catch(error => { console.error(error.message); process.exitCode = 1; });
