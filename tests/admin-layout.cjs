const path = require('node:path');
const assert = require('node:assert/strict');

module.exports = async function checkAdminLayout(page, artifacts) {
    const urls = await page.locator('a.nav-item[href*="page="]').evaluateAll(items => items.map(item => item.href));
    assert.ok(urls.length >= 10);
    const issues = [];
    for (const url of urls) {
        const name = new URL(url).searchParams.get('page');
        await page.goto(url);
        await page.locator('.admin-main').waitFor({timeout:4000});
        assert.doesNotMatch(await page.locator('body').innerText(), /Tình trạng kết nối phân hệ|\b(?:Phase|UC|migration)\s*\d/i);
        if (name === 'accounts' || name === 'incidents') {
            const option = page.locator('.submit-options input[type=checkbox]');
            await option.check();
            assert.ok(await option.evaluate(el => new FormData(el.form).has(el.name)));
            await option.uncheck();
            assert.ok(await option.evaluate(el => !new FormData(el.form).has(el.name)));
        }
        if (name === 'operations') assert.ok(await page.locator('button:has-text("Phân ca")').count());
        for (const width of [1920, 1440, 1280, 1024, 768, 390]) {
            await page.setViewportSize({width, height:900});
            await page.evaluate(async () => {
                await document.fonts.ready;
                await Promise.all(document.querySelector('.sidebar').getAnimations().map(a => a.finished));
            });
            const problems = await page.evaluate(() => {
                const problems = [];
                const rect = el => el.getBoundingClientRect();
                if (document.documentElement.scrollWidth > innerWidth + 1) problems.push('page overflow');
                for (const form of document.querySelectorAll('.management-form.panel-form')) {
                    const panel = rect(form.parentElement);
                    const box = rect(form);
                    if (box.left-panel.left < 12 || panel.right-box.right < 12 || form.scrollWidth > form.clientWidth+1)
                        problems.push('form spacing '+form.className);
                }
                for (const group of document.querySelectorAll('.submit-options')) {
                    const button = rect(group.querySelector('button'));
                    const label = rect(group.querySelector('label'));
                    if ((button.right > label.left && button.bottom > label.top) || (innerWidth>=1280 && label.left<button.right))
                        problems.push('checkbox order '+group.innerText);
                }
                for (const input of document.querySelectorAll('.equipment-section [name=note], .panel-form .field input')) {
                    if (parseFloat(getComputedStyle(input).borderRadius)<12 || rect(input).height<44)
                        problems.push('input style '+input.name);
                }
                for (const select of document.querySelectorAll('.admin-workspace select:not([multiple])')) {
                    if (parseFloat(getComputedStyle(select).borderTopLeftRadius) < rect(select).height / 2)
                        problems.push('square select '+select.name);
                }
                for (const item of document.querySelectorAll('.equipment-filters button, .equipment-grid > :only-child, .overview-stats > :last-child')) {
                    const parent = item.parentElement;
                    const right = rect(parent).right - parseFloat(getComputedStyle(parent).paddingRight);
                    if (Math.abs(rect(item).right-right)>2) problems.push('unused space '+parent.className);
                }
                for (const button of document.querySelectorAll('.admin-workspace .button')) {
                    const b = rect(button);
                    if (!b.width) continue;
                    if (button.closest('.table-scroll')) {
                        const cell = rect(button.closest('td'));
                        if (b.right > cell.right+1 || b.left < cell.left-1) problems.push('cell overflow '+button.textContent.trim());
                        continue;
                    }
                    const panel = rect(button.closest('.panel,.admin-topbar,.equipment-card,.admin-main'));
                    if (b.right > Math.min(innerWidth,panel.right)+1 || b.left < panel.left-1) problems.push('overflow '+button.textContent.trim());
                    const field = button.previousElementSibling?.querySelector('input,select,textarea');
                    if (field && rect(field).right <= b.left && rect(field).bottom > b.top &&
                        Math.abs((rect(field).top+rect(field).bottom-b.top-b.bottom)/2)>2)
                        problems.push('offset '+button.textContent.trim());
                }
                return problems;
            });
            if (problems.length) issues.push([name,width,problems]);
            if (width===1440 || width===390) await page.screenshot({fullPage:true,path:path.join(artifacts,'layout-'+name+'-'+width+'.png')});
            if (name === 'equipment' && width === 1440 && await page.evaluate(() => CSS.supports('appearance','base-select'))) {
                const branch = page.locator('#branch-select');
                await branch.click();
                await page.waitForSelector('#branch-select:open');
                await page.screenshot({path:path.join(artifacts,'layout-dropdown.png'),clip:{x:740,y:0,width:700,height:250}});
                await page.keyboard.press('Escape');
            }
        }
    }
    console.log(JSON.stringify(issues));
    assert.equal(issues.length,0);
    console.log('PASS admin layout', urls.length, 'pages');
};
