const assert=require('node:assert/strict');
const path=require('node:path');
const {chromium}=require(process.env.PLAYWRIGHT_MODULE || 'playwright');
(async()=>{
const browser=await chromium.launch({channel:'msedge',headless:true});
try{
const page=await browser.newPage({viewport:{width:1440,height:1000}});const errors=[];
page.on('pageerror',e=>errors.push(e.message));page.on('response',r=>{if(r.status()>=400)errors.push(r.url());});
const base=process.env.TEST_BASE_URL || 'http://127.0.0.1:8088';
await page.goto(base+'/staff.php');await page.locator('.staff-hero').waitFor();
assert.match(await page.locator('.staff-hero').innerText(),/Trần Hoàng Nam/);
assert.equal(await page.locator('[data-page="technical"]').count(),0);
await page.locator('[data-action="clock-out"]').click();
assert.equal(await page.locator('#save-button').innerText(),'Đi đến chốt ca');
await page.locator('#save-button').click();
assert.equal(await page.locator('#edit-dialog').evaluate(el=>el.open),false);
assert.equal(await page.locator('[data-page="closing"]').getAttribute('aria-current'),'page');
await page.locator('[data-page="workday"]').click();

await page.screenshot({path:path.join(__dirname,'artifacts','staff-desktop.png'),fullPage:true,animations:'disabled'});
await page.locator('[data-page="service"]').click();
assert.equal(await page.locator('#staff-transactions tbody tr').count(),3);
await page.locator('[data-action="request"][data-id="PR1006"]').click();
await page.locator('[name="note"]').fill('Khách báo chưa mở lượt sau khi thanh toán');await page.locator('#save-button').click();
await page.locator('[data-page="closing"]').click();await page.locator('[data-action="staff-close"]').click();await page.locator('#save-button').click();assert.match(await page.locator('#form-error').innerText(),/Còn yêu cầu/);await page.locator('#edit-dialog [data-close-dialog]').click();
await page.goto(base+'/admin.php?page=reports');await page.locator('[data-action="resolve-request"]').click();await page.locator('[name="resolution"]').fill('Đã kiểm tra và hỗ trợ khách hoàn tất lượt chụp');await page.locator('#save-button').click();
await page.goto(base+'/staff.php');await page.locator('[data-page="closing"]').click();await page.locator('[data-action="staff-close"]').click();await page.locator('#save-button').click();assert.equal(await page.locator('[data-action="staff-close"]').count(),0);
const state=await page.evaluate(()=>JSON.parse(sessionStorage.getItem('photorain.admin.v1')));assert.equal(state.closings[0].amount,290000);assert.equal(state.closings[0].count,3);
await page.locator('[data-page="workday"]').click();await page.locator('[data-action="clock-out"]').click();await page.locator('#save-button').click();assert.match(await page.locator('.staff-shift').innerText(),/Đã kết thúc ca/);
await page.locator('.staff-demo-controls summary').click();await page.locator('#staff-profile').selectOption('TK04');await page.locator('[data-page="technical"]').click();assert.equal(await page.locator('[data-action="inspect"]').count(),3);
await page.locator('[data-action="inspect"][data-id="B03"]').click();await page.locator('[name="note"]').fill('Kiểm tra đầu in, cần bổ sung giấy');await page.locator('#save-button').click();assert.match(await page.locator('#admin-content').innerText(),/Kiểm tra đầu in/);
await page.locator('#staff-profile').selectOption('TK06');await page.locator('[data-page="materials"]').click();assert.equal(await page.locator('.staff-material').count(),1);await page.locator('[data-action="material"]').click();await page.locator('#staff-media-dialog[open]').waitFor();await page.locator('#staff-media-dialog [data-close-dialog]').click();
await page.locator('#staff-profile').selectOption('TK05');assert.match(await page.locator('#admin-content').innerText(),/không hoạt động/);assert.equal(await page.locator('[data-action="material"]').count(),0);
await page.locator('#staff-profile').selectOption('TK02');await page.locator('#staff-clock').fill('2026-10-08T14:00');await page.locator('#staff-clock').dispatchEvent('change');await page.locator('[data-action="clock-in"]').click();await page.locator('#save-button').click();assert.match(await page.locator('.staff-shift').innerText(),/Đã vào ca lúc 14:00/);
await page.setViewportSize({width:390,height:844});await page.locator('.staff-demo-controls summary').click();await page.screenshot({path:path.join(__dirname,'artifacts','staff-mobile.png'),fullPage:true,animations:'disabled'});
assert.ok(await page.locator('#sidebar').evaluate(el=>el.getBoundingClientRect().right<=0));
assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));assert.deepEqual(errors,[]);console.log('PASS staff: personal attendance, scoped transactions, issue handoff, closing guards and totals, technician, Media access, locked account, mobile, no browser errors');
}finally{await browser.close();}
})().catch(e=>{console.error(e);process.exit(1)});
