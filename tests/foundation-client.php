<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/bootstrap.php';

// Only synthetic inputs. Every select below fails validation before a network request.
$client = new SupabaseClient('https://test.invalid', 'sb_publishable_fixture');
$invalidCases = [
    fn() => new SupabaseClient('http://test.invalid', 'sb_publishable_fixture'),
    fn() => new SupabaseClient('https://test.invalid/path', 'sb_publishable_fixture'),
    fn() => new SupabaseClient('https://test.invalid', 'sb_secret_fixture'),
    fn() => $client->select('../media_files'),
    fn() => $client->select('branches', [], "a.b.c\r\nX-Test: yes"),
];
foreach ($invalidCases as $case) {
    try {
        $case();
    } catch (InvalidArgumentException $expected) {
        continue;
    }
    throw new RuntimeException('Expected invalid configuration or request to be rejected.');
}
echo "PASS Supabase configuration, table and token validation (offline)\n";
