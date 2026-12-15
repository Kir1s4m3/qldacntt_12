const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const net = require('node:net');
const path = require('node:path');

async function run() {
    const probe = net.createServer().listen(0, '127.0.0.1');
    await once(probe, 'listening');
    const port = probe.address().port;
    await new Promise(resolve => probe.close(resolve));
    const origin = 'http://127.0.0.1:' + port;
    const fs = require('node:fs');
    const artifacts = path.join(__dirname,'artifacts');
    fs.mkdirSync(artifacts,{recursive:true});
    const sessions = fs.mkdtempSync(path.join(artifacts,'auth-session-'));
    const server = spawn(process.env.PHP_BIN || 'php', ['-d','session.save_path='+sessions,'-S','127.0.0.1:' + port, path.join(__dirname,'auth-router.php')], {stdio:'ignore'});
    let cookie = '';
    async function send(route, fields) {
        const response = await fetch(origin + route, {redirect:'manual', headers:{cookie},
            method:fields ? 'POST' : 'GET', body:fields ? new URLSearchParams(fields) : undefined});
        const session = response.headers.get('set-cookie');
        if (session) cookie = session.split(';')[0];
        return {status:response.status, html:await response.text()};
    }
    try {
        let page;
        for (let i=0; i<40 && !page; i++) {
            try { page=await send('/staff.php'); }
            catch { await new Promise(resolve => setTimeout(resolve,50)); }
        }
        const csrf = html => html.match(/name="csrf" value="([^"]+)"/)[1];
        const initial = cookie;
        assert.equal((await send('/staff.php',{action:'login',csrf:'wrong'})).status,403);
        assert.equal((await send('/staff.php',{action:'login',csrf:csrf(page.html),email:'test@example.invalid',password:'fixture'})).status,303);
        assert.notEqual(cookie,initial);
        const staff = await send('/staff.php');
        assert.match(staff.html,/Nhân viên trực ca/);
        assert.match(staff.html,/2026-12-11T09:00:00Z/);
        assert.match((await send('/staff.php?page=operations')).html,/Lịch làm và chấm công/);
        const finance = (await send('/staff.php?page=finance')).html;
        assert.match(finance,/1 giao dịch đã thanh toán/);
        assert.match(finance,/Xác nhận chốt ca/);
        assert.doesNotMatch(finance,/name="(scope|declared|reason|vnpay_total)"/);
        assert.equal((await send('/staff.php?page=finance',{action:'reconcile_revenue',csrf:csrf(staff.html)})).status,403);
        assert.equal((await send('/staff.php?page=operations',{action:'review_payroll',csrf:csrf(staff.html)})).status,403);
        assert.equal((await send('/admin.php')).status,403);
        assert.equal((await send('/staff.php?branch=other')).status,403);
        assert.equal((await send('/staff.php',{action:'account',branch:'branch-a',csrf:csrf(staff.html)})).status,403);
        assert.equal((await send('/staff.php',{action:'logout',csrf:csrf(staff.html)})).status,303);
        assert.match((await send('/staff.php')).html,/autocomplete="current-password"/);
        console.log('PASS simulated HTTP login, CSRF, session rotation, refresh, branch and role denial, logout');
    } finally {
        server.kill();
        await once(server,'close');
        for (const file of fs.readdirSync(sessions)) fs.unlinkSync(path.join(sessions,file));
        fs.rmdirSync(sessions);
    }
}
run().catch(error=>{console.error(error.message);process.exitCode=1;});
