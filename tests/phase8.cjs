// Run the release checks against isolated fixture servers and in-memory databases.
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const suites = [
    'foundation-client.php', 'foundation-db.cjs', 'auth-session.cjs',
    'phase3-vnpay-unit.php', 'phase3-db.cjs', 'phase3-http.cjs', 'phase3-kiosk-ux.cjs',
    'phase4-storage-unit.php', 'phase4-db.cjs', 'phase4-http.cjs', 'phase4-browser.cjs',
    'phase5-unit.php', 'phase5-db.cjs', 'phase5-http.cjs', 'phase5-browser.cjs',
    'phase67-db.cjs',
];
const failed = [];
for (const suite of suites) {
    console.log('\n' + suite);
    const executable = suite.endsWith('.php') ? process.env.PHP_BIN || 'php' : process.execPath;
    const result = spawnSync(executable, [path.join(__dirname, suite)], {
        cwd: path.dirname(__dirname),
        stdio: 'inherit',
        env: { ...process.env, PHASE8_LOAD: '1' },
    });
    if (result.error) console.error(result.error.message);
    if (result.status !== 0) failed.push(suite);
}
console.log(`\nPassed ${suites.length - failed.length}/${suites.length}`);
if (failed.length) {
    console.error('Failed:', failed.join(', '));
    process.exitCode = 1;
}
