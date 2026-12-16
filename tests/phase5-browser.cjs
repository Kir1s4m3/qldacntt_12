// Playwright E2E for Phase 5 Admin/Staff operations: equipment/booths, UC04 incidents,
// inventory warehouse movements, print issues and reprints, private Media upload, role guards & 390px responsive.
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');

const VALID_PNG = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAADklEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    'base64'
);

async function run() {
    const probe = net.createServer().listen(0, '127.0.0.1');
    await once(probe, 'listening');
    const port = probe.address().port;
    await new Promise((r) => probe.close(r));
    const origin = `http://127.0.0.1:${port}`;

    const artifacts = path.join(__dirname, 'artifacts');
    fs.mkdirSync(artifacts, { recursive: true });
    const stateFile = path.join(artifacts, `phase5-br-state-${process.pid}.json`);
    const photoDir = path.join(artifacts, `phase5-br-photo-${process.pid}`);
    const mediaDir = path.join(artifacts, `phase5-br-media-${process.pid}`);
    const sessDir = fs.mkdtempSync(path.join(artifacts, 'phase5-br-sess-'));

    const server = spawn(
        process.env.PHP_BIN || 'php',
        ['-d', `session.save_path=${sessDir}`, '-S', `127.0.0.1:${port}`, path.join(__dirname, 'phase5-router.php')],
        { stdio: 'ignore', env: { ...process.env, PHASE5_TEST_STATE: stateFile, PHASE5_PHOTO_DIR: photoDir, PHASE5_MEDIA_DIR: mediaDir } }
    );

    let browser;
    try {
        browser = await chromium.launch({
            headless: true,
            channel: process.env.BROWSER_CHANNEL || 'msedge',
        });
        for (let i = 0; i < 40; i++) {
            try {
                if ((await fetch(`${origin}/admin.php`)).status === 200) break;
            } catch {
                await new Promise((r) => setTimeout(r, 50));
            }
        }

        const errors = [];
        const ctx = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
        const page = await ctx.newPage();
        page.on('pageerror', (e) => errors.push(e.message));
        page.on('response', (res) => {
            if (res.status() >= 400 && !res.url().includes('page=photos')) {
                errors.push(`${res.status()} ${res.url()}`);
            }
        });

        // 1. Login as Owner on admin.php
        await page.goto(`${origin}/admin.php`);
        await page.locator('input[name="email"]').fill('owner5@example.invalid');
        await page.locator('input[name="password"]').fill('fixture');
        await page.locator('button[value="login"]').click();
        await page.getByRole('heading', { name: /Tổng quan/i }).waitFor();
        if (process.argv.includes('--layout')) {
            await require('./admin-layout.cjs')(page, artifacts);
            return;
        }

        await page.locator('a.nav-item', { hasText: 'Ca làm & tiền lương' }).click();
        await page.locator('[name=payroll_month]').fill('2026-11');
        const csv = page.waitForEvent('download',{timeout:5000});
        await page.getByRole('button',{name:/Xuất bảng lương/}).click();
        const file = await csv;
        assert.equal(file.suggestedFilename(),'bang-luong-2026-11.csv');
        assert.match(fs.readFileSync(await file.path(),'utf8'),/2500000,"Đã duyệt"/);
        const shift = page.locator('form:has([name=shift_slot])');
        assert.equal(await shift.locator('[type=datetime-local],[type=time]').count(), 0);
        await shift.locator('[name=work_date]').fill('2026-12-22');
        await shift.locator('[name=shift_slot]').selectOption('afternoon');
        await shift.evaluate(form => {
            for (const name of ['starts','ends']) {
                const input = document.createElement('input');
                Object.assign(input, {name, type:'hidden', value:'2026-12-22T03:14'});
                form.append(input);
            }
        });
        await shift.getByRole('button',{name:'Phân ca'}).click();
        await page.getByText('Đã phân ca cho nhân viên.').waitFor({timeout:5000});
        const saved = JSON.parse(fs.readFileSync(stateFile,'utf8')).test_shifts[0];
        assert.equal(saved.starts_at,'2026-12-22T14:00:00+07:00');
        assert.equal(saved.ends_at,'2026-12-22T22:00:00+07:00');
        const demo = await ctx.newPage();
        await demo.goto(origin + '/demo-team');
        await demo.locator('[data-action="add-shift"]').click({timeout:5000});
        await demo.locator('[name="name"]').selectOption('Nguyễn Minh Anh');
        await demo.locator('[name="date"]').fill('2026-10-08');
        await demo.locator('[name=shift_slot]').selectOption('morning');
        await demo.locator('#save-button').click();
        assert.match(await demo.locator('#form-error').innerText(), /trùng thời gian/);
        await demo.locator('[name=shift_slot]').selectOption('afternoon');
        await demo.locator('#save-button').click();
        await demo.locator('#edit-dialog').waitFor({state:'hidden',timeout:5000});
        const added = demo.locator('tbody tr').filter({hasText:'Nguyễn Minh Anh'}).filter({hasText:'2026-10-08'}).filter({hasText:'14:00 – 22:00'});
        assert.equal(await added.count(),1);
        await added.getByText('Sửa ca').click();
        assert.equal(await demo.locator('[name=shift_slot]').inputValue(),'afternoon');
        await demo.close();
        await page.locator('a.nav-item', { hasText: 'Đối soát & chốt ca' }).click();
        await page.locator('[name=scope]').selectOption('all');
        await page.getByRole('button',{name:'Xem báo cáo'}).click();
        assert.match(await page.locator('.revenue-summary').innerText(), /150.000/);
        assert.match(await page.locator('.work-finance-page').innerText(), /70.000/);
        assert.equal(await page.locator('[name=declared]').count(),0);
        await page.getByRole('link',{name:'Cơ sở A',exact:true}).click();
        await page.locator('[name=starts][type=datetime-local]').fill('2010-01-03T08:00');
        await page.locator('[name=ends][type=datetime-local]').fill('2010-01-03T12:00');
        await page.getByRole('button',{name:'Xem báo cáo'}).click();
        assert.match(await page.locator('.work-finance-page').innerText(), /Không có giao dịch/);
        const closeForm = page.locator('[data-close-shift]');
        assert.equal(await closeForm.locator('input:not([type=hidden]), textarea').count(),0);
        await page.locator('a.nav-item', { hasText: 'Đối soát & chốt ca' }).click();
        assert.match(await page.locator('.work-finance-page').innerText(), /REF-001/);
        assert.equal(await closeForm.locator('input:not([type=hidden]), textarea').count(),0);
        await page.locator('[name=expected_total]').evaluate(el=>el.value='70000');
        await page.getByRole('button',{name:'Xác nhận chốt ca'}).click();
        assert.match(await page.locator('body').innerText(), /Giao dịch đã thay đổi/);
        assert.equal(await page.locator('.closed-shift').count(),0);
        await page.getByRole('button',{name:'Xác nhận chốt ca'}).click();
        const receipt = await page.locator('.closed-shift').innerText();
        assert.match(receipt,/Nguyễn An/);
        assert.match(receipt,/1 giao dịch thành công/);
        assert.doesNotMatch(receipt,/Thực thu/);
        assert.match(receipt,/Doanh thu đã chốt 80.000/);
        const review = page.locator('form[data-reconcile]');
        await review.locator('[name=vnpay_total]').fill('80000');
        assert.equal(await review.locator('[name=reason]').isVisible(),false);
        await review.locator('[name=vnpay_total]').fill('70000');
        assert.equal(await review.locator('[name=reason]').isVisible(),true);
        assert.equal(await review.evaluate(form => form.checkValidity()),false);
        await review.locator('[name=reason]').fill('Đã kiểm tra REF-001');
        await review.getByRole('button',{name:'Xác nhận đối soát'}).click();
        assert.match(await page.locator('.closed-shift').innerText(), /Đã kiểm tra REF-001/);
        await page.locator('a.nav-item', { hasText: 'Tra cứu ảnh khách' }).click();
        const search = page.locator('.photo-search');
        await search.waitFor();
        for (const width of [390, 1024, 1440]) {
            await page.setViewportSize({ width, height: 1000 });
            if (width === 390) {
                await page.waitForFunction(() => document.querySelector('.sidebar').getBoundingClientRect().right <= 0);
            }
            const bounds = await search.locator('input:visible, select, button').evaluateAll(
                items => items.map(item => item.getBoundingClientRect().toJSON())
            );
            assert.equal(bounds.length, 5);
            assert.equal(bounds[4].height, bounds[3].height);
            if (width > 390) assert.equal(bounds[4].bottom, bounds[3].bottom);
            else assert.equal(bounds[4].width, bounds[3].width);
            assert.ok(await search.evaluate(form => form.scrollWidth <= form.clientWidth));
            assert.equal(await search.locator('select').evaluate(el => getComputedStyle(el).borderRadius), '999px');
            await search.screenshot({ path: path.join(artifacts, 'photo-search-' + width + '.png') });
        }
        await search.getByRole('button', {name:'Tra cứu'}).click();
        await search.waitFor();

        // Equipment page: add booth & verify card + supply meters
        await page.locator('a.nav-item', { hasText: 'Phòng & máy chụp' }).click();
        for (const width of [390, 1440]) {
            await page.setViewportSize({ width, height: 1000 });
            const filters = page.locator('.equipment-filters');
            assert.equal(await filters.count(), 2);
            for (const form of await filters.all()) {
                const boxes = await form.locator('input:visible, select, button').evaluateAll(
                    controls => controls.map(control => control.getBoundingClientRect().toJSON())
                );
                assert.equal(boxes.length, 3);
                for (const box of boxes) {
                    assert.equal(box.height, boxes[2].height);
                    if (width === 390) {
                        assert.equal(box.left, boxes[2].left);
                        assert.equal(box.right, boxes[2].right);
                        assert.ok(box.right <= width);
                    } else {
                        assert.equal(box.bottom, boxes[2].bottom);
                    }
                }
            }
        }
        await page.locator('input[name="code"][placeholder="K03"]').fill('K03');
        await page.locator('input[name="display_name"]').fill('Máy chụp K03');
        await page.locator('input[name="concept"]').fill('Pink Mirror');
        await page.locator('button[value="upsert_booth"]').click();
        await page.locator('.equipment-card', { hasText: 'Máy chụp K03' }).waitFor();
        await page.locator('.equipment-grid').screenshot({path:path.join(artifacts,'layout-two-booths.png')});

        // Compare the action columns for failed and successful simulated print jobs.
        const fixture = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
        fixture.prints = [false, true].map((done, i) => ({
            id: 'job-' + i, order_code: 'PR-20261214-000' + i, session_code: 'SESSION-000' + i,
            session_id: 'session-' + i, booth_name: 'Máy chụp K02', kind: 'initial',
            status: done ? 'printed' : 'failed', simulated: true, supplies_deducted: done,
            requested_copies: 5, printed_copies: done ? 5 : 0, wasted_copies: 0,
            confirmed_by_email: 'owner5@example.invalid',
        }));
        fs.writeFileSync(stateFile, JSON.stringify(fixture));
        await page.locator('a.nav-item', { hasText: 'Đơn, thanh toán & in' }).click();
        await page.locator('[data-print-dialog="print-issue"]').waitFor();
        for (const width of [1440, 1024, 390]) {
            await page.setViewportSize({ width, height: 1000 });
            const jobs = page.locator('.print-jobs');
            if (width === 390) {
                await page.waitForFunction(() => document.querySelector('.sidebar').getBoundingClientRect().right <= 0);
            }
            await jobs.screenshot({ path: path.join(artifacts, 'print-jobs-' + width + '.png') });
            const [confirm, reprint] = await jobs.locator('[data-print-dialog="reprint"]').evaluateAll(
                buttons => buttons.map(button => button.getBoundingClientRect().right)
            );
            assert.equal(confirm, reprint);
            assert.ok(reprint <= width);
            assert.equal(await jobs.locator('input').count(), 0);
            await jobs.getByText('Báo lỗi', {exact:true}).click();
            assert.equal(await page.locator('#print-issue [name=print_job_id]').inputValue(), 'job-1');
            await page.locator('#print-issue [name=printed_copies]').fill('4');
            await page.locator('#print-issue [name=wasted_copies]').fill('2');
            assert.equal(await page.locator('#print-issue form').evaluate(form => form.checkValidity()), false);
            await page.locator('#print-issue [data-cancel]').click();
            await jobs.locator('[data-print-dialog="reprint"]').first().click();
            assert.equal(await page.locator('#reprint [name=session_id]').inputValue(), 'session-0');
            assert.equal(await page.locator('#reprint form').evaluate(form => form.checkValidity()), false);
            await page.locator('#reprint [data-cancel]').click();
            assert.ok(await jobs.evaluate(table => table.parentElement.scrollWidth <= table.parentElement.clientWidth));
        }
        await page.setViewportSize({ width: 1440, height: 1000 });
        await page.locator('[data-print-dialog="print-issue"]').click();
        await page.locator('#print-issue [name=printed_copies]').fill('4');
        await page.locator('#print-issue [name=wasted_copies]').fill('1');
        await page.locator('#print-issue textarea').fill('Một bản bị sọc');
        await page.locator('#print-issue [name=action]').click();
        assert.match(await page.locator('.print-jobs').innerText(), /Một bản bị sọc/);
        await page.locator('[data-print-dialog="reprint"]').last().click();
        await page.locator('#reprint textarea').fill('Bù bản bị sọc');
        await page.locator('#reprint [name=action]').click();
        assert.match(await page.locator('.print-jobs').innerText(), /Bù bản bị sọc/);
        const refreshed = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
        refreshed.prints.push({...fixture.prints[0], id:'job-old', order_code:'PR-OLD', status:'queued'});
        for (const job of refreshed.prints) delete job.simulated;
        fs.writeFileSync(stateFile, JSON.stringify(refreshed));
        const oldRow = page.locator('.print-jobs tr', {hasText:'PR-OLD'});
        await page.getByText(/Chưa nhận được kết quả in/).waitFor({timeout:16000});
        assert.deepEqual(await oldRow.locator('button').allTextContents(), ['Báo lỗi']);
        assert.equal(await page.locator('.print-dialog').count(), 2);
        // Inventory page: Owner adds shared catalog item with supply_kind, Manager cannot see global catalog form
        await page.locator('a.nav-item', { hasText: 'Vật tư & phụ kiện' }).click();
        await page.locator('input[name="sku"]').fill('PK-BAND-01');
        await page.locator('input[name="name"][placeholder="Giấy in 10x15"]').fill('Băng đô tai thỏ');
        const ownerCatForm = page.locator('form', { hasText: 'Thêm / Cập nhật danh mục (Owner)' });
        await ownerCatForm.locator('select[name="item_type"]').selectOption('accessory');
        await ownerCatForm.locator('input[name="opening_qty"]').fill('6');
        await page.locator('button[value="upsert_inventory_item"]').click();
        await page.getByRole('cell', { name: /Băng đô tai thỏ/ }).waitFor();

        // Incidents page: open incident & inspect UI
        await page.locator('a.nav-item', { hasText: 'Sự cố & bảo trì' }).click();
        await page.locator('input[name="summary"]').fill('Đèn studio chập chờn');
        await page.locator('button[value="open_incident"]').click();
        await page.getByText('Đèn studio chập chờn').waitFor();

        // Claim & resolve as Owner
        await page.locator('button[value="claim_incident"]').first().click();
        await page.locator('input[name="resolution_note"]').fill('Đã siết lại jack nguồn đèn');
        await page.locator('input[name="return_booth_ready"]').check();
        await page.locator('button[value="resolve_incident"]').click();
        await page.getByText('Đã siết lại jack nguồn đèn').waitFor();

        // Media page: create folder + upload PNG asset
        await page.locator('a.nav-item', { hasText: 'Kho tư liệu Media' }).click();
        await page.locator('input[name="name"][placeholder*="Khung Noel"]').fill('Bộ khung Tết');
        await page.locator('button[value="upsert_media_folder"]').click();
        await page.locator('input[name="name"][placeholder*="Overlay"]').fill('Tết Sticker 01');
        await page.locator('input[type="file"][name="media_file"]').setInputFiles({
            name: 'tet-sticker.png',
            mimeType: 'image/png',
            buffer: VALID_PNG,
        });
        await page.locator('button[value="upload_media_asset"]').click();
        await page.getByText('Tết Sticker 01').waitFor();

        // Responsive 390px layout check + menu toggle
        await page.setViewportSize({ width: 390, height: 844 });
        const overflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth + 1);
        assert.equal(overflow, false, 'Admin responsive 390px must not overflow');
        await page.locator('#menu-toggle').click();
        assert.equal(await page.locator('#sidebar').evaluate((el) => el.classList.contains('open')), true);

        // 2. Role-scoped workspace checks on staff.php for Media
        const mCtx = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
        const mPage = await mCtx.newPage();
        mPage.on('pageerror', (e) => errors.push(e.message));
        await mPage.goto(`${origin}/staff.php`);
        await mPage.locator('input[name="email"]').fill('media5@example.invalid');
        await mPage.locator('input[name="password"]').fill('fixture');
        await mPage.locator('button[value="login"]').click();
        await mPage.getByRole('heading', { name: /Tổng quan/i }).waitFor();
        // Media MUST only see Media Library, NOT Inventory, Equipment, or Customer Photos!
        assert.equal(await mPage.locator('a.nav-item', { hasText: 'Kho tư liệu Media' }).count(), 1);
        assert.equal(await mPage.locator('a.nav-item', { hasText: 'Tra cứu ảnh khách' }).count(), 0);
        assert.equal(await mPage.locator('a.nav-item', { hasText: 'Vật tư & phụ kiện' }).count(), 0);
        fs.mkdirSync(photoDir,{recursive:true});
        fs.writeFileSync(path.join(photoDir,'00000000-0000-4000-8000-000000000077_0'),VALID_PNG);
        fs.writeFileSync(path.join(photoDir,'00000000-0000-4000-8000-000000000078_0'),VALID_PNG);
        await mPage.locator('a.nav-item',{hasText:'Kho tư liệu Media'}).click();
        const openPicker = mPage.getByRole('button',{name:'Upload lên Media Library'});
        const picker = mPage.getByRole('dialog');
        const checks = picker.getByRole('checkbox');
        const submit = picker.getByRole('button',{name:'Chọn',exact:true});
        const destination = mPage.locator('#media-upload select[name=folder_id]');
        const [dest] = await destination.selectOption({label:'Bộ khung Tết'});
        await openPicker.click();
        await mPage.waitForFunction(()=>document.querySelector('.picker-grid img')?.naturalWidth>0,null,{timeout:5000});
        assert.equal(await picker.locator('#picker-folder').innerText(),'Bộ khung Tết');
        await checks.first().check();
        await picker.getByText('Hủy').click();
        await openPicker.click();
        assert.equal(await submit.isDisabled(),true);
        await picker.locator('img').first().click();
        await checks.last().check();
        await submit.click();
        const links=mPage.getByRole('link',{name:'Tải ảnh ghép'});
        await links.nth(1).waitFor({timeout:5000});
        await mPage.reload();
        assert.equal(await links.count(),2);
        assert.equal(await mPage.locator('select[name=folder]').inputValue(),dest);
        await mPage.setViewportSize({ width: 390, height: 844 });
        await openPicker.click();
        assert.equal(await picker.evaluate(el => el.scrollWidth <= el.clientWidth + 1),true);
        assert.equal(await picker.locator('input:disabled').count(),2);
        await mPage.keyboard.press('Escape');
        await mPage.setViewportSize({ width: 1440, height: 1000 });
        const photoDownload=mPage.waitForEvent('download',{timeout:5000});
        await links.first().click();
        assert.deepEqual(fs.readFileSync(await (await photoDownload).path()),VALID_PNG);
        await mPage.getByRole('button',{name:'Bỏ khỏi thư mục'}).first().click();
        await links.nth(1).waitFor({state:'detached',timeout:5000});
        assert.equal(await links.count(),1);
        const deniedRes = await mPage.goto(`${origin}/staff.php?branch=00000000-0000-4000-8000-000000000010&page=photos`);
        assert.equal(deniedRes.status(), 403);

        assert.deepEqual(errors, [], 'Zero unexpected JS/HTTP errors expected');
        console.log('PASS Phase 5 Playwright E2E: Owner CRUD (booths, inventory, UC04, media upload), Media role isolation, 390px mobile layout');
    } finally {
        await browser?.close();
        server.kill();
        await once(server, 'close');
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
