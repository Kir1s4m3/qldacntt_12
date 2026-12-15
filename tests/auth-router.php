<?php
declare(strict_types=1);
if (PHP_SAPI !== 'cli-server') {
    http_response_code(404);
    exit;
}
require dirname(__DIR__) . '/app/bootstrap.php';

final class FixtureClient extends SupabaseClient
{
    protected function request(string $path, ?string $token, ?array $payload = null): array
    {
        if (str_starts_with($path, '/auth/v1/token')) {
            $refresh = isset($payload['refresh_token']);
            if (!$refresh && ($payload['password'] ?? '') !== 'fixture') {
                throw new RuntimeException('Rejected');
            }
            return ['access_token'=>'a.b.c', 'refresh_token'=>'fixture', 'expires_in'=>$refresh ? 3600 : 1];
        }
        if ($token !== 'a.b.c') {
            throw new RuntimeException('Missing token');
        }
        if (str_starts_with($path, '/rest/v1/branches?')) {
            return [['id'=>'branch-a','name'=>'Cơ sở A']];
        }
        if (str_starts_with($path, '/rest/v1/branch_memberships?')) {
            return [['branch_id'=>'branch-a','role'=>'staff']];
        }
        if ($path === '/auth/v1/logout?scope=local') {
            return [];
        }
        if ($path === '/rest/v1/rpc/workforce_summary') {
            return ['employees'=>[], 'shifts'=>[], 'payroll'=>[]];
        }
        if ($path === '/rest/v1/rpc/finance_report') {
            return ['total'=>1500,'count'=>1,'anomalies'=>0,'can_close'=>true];
        }
        if (str_starts_with($path, '/rest/v1/staff_shifts?')) {
            return [['starts_at'=>'2026-12-11T09:00:00Z']];
        }
        throw new RuntimeException('Unexpected fixture request');
    }
}
AccessController::handle($config, str_starts_with($_SERVER['REQUEST_URI'], '/admin.php'),
    new FixtureClient('https://fixture.invalid','sb_publishable_fixture'));
