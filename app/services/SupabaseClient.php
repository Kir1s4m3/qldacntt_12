<?php
declare(strict_types=1);

/** Server-side Auth and PostgREST transport for authenticated employees. */
class SupabaseClient
{
    private string $origin;
    private string $publishableKey;

    public function __construct(string $origin, string $publishableKey)
    {
        if (!preg_match('~^https://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?/?$~iD', $origin)
            || !preg_match('/^sb_publishable_[A-Za-z0-9_-]+$/D', $publishableKey)) {
            throw new InvalidArgumentException('Supabase configuration is missing or invalid.');
        }
        $this->origin = rtrim($origin, '/');
        $this->publishableKey = $publishableKey;
    }

    public static function fromEnvironment(): self
    {
        $settings = ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        return new self($settings['SUPABASE_URL'], $settings['SUPABASE_PUBLISHABLE_KEY']);
    }

    public function select(string $table, array $query = [], ?string $userToken = null): array
    {
        if (!preg_match('/^[a-z][a-z0-9_]*$/D', $table)) {
            throw new InvalidArgumentException('Invalid table name.');
        }
        return $this->request('/rest/v1/' . $table . '?' . http_build_query($query, '', '&', PHP_QUERY_RFC3986), $userToken);
    }

    public function rpc(string $function, string $userToken, array $params = []): array
    {
        if (!preg_match('/^[a-z][a-z0-9_]*$/D', $function)) {
            throw new InvalidArgumentException('Invalid RPC name.');
        }
        return $this->request('/rest/v1/rpc/' . $function, $userToken, $params);
    }

    public function password(string $email, string $password): array
    {
        return $this->request('/auth/v1/token?grant_type=password', null, compact('email', 'password'));
    }

    public function refresh(string $token): array
    {
        return $this->request('/auth/v1/token?grant_type=refresh_token', null, ['refresh_token' => $token]);
    }

    public function logout(string $token): void
    {
        $this->request('/auth/v1/logout?scope=local', $token, []);
    }

    public function account(string $token, array $params): array
    {
        return $this->request('/rest/v1/rpc/manage_branch_account', $token, $params);
    }

    public function branchAccounts(string $token, string $site): array
    {
        return $this->request('/rest/v1/rpc/branch_accounts', $token, ['site' => $site]);
    }

    public function lockEmployee(string $token, string $email, bool $locked): void
    {
        $this->request('/rest/v1/rpc/set_employee_lock', $token, ['employee_email' => $email, 'disable' => $locked]);
    }

    protected function request(string $path, ?string $userToken, ?array $payload = null): array
    {
        $headers = ['Accept: application/json', 'apikey: ' . $this->publishableKey];
        if ($userToken !== null) {
            if (!preg_match('/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/D', $userToken)) {
                throw new InvalidArgumentException('Invalid session token.');
            }
            $headers[] = 'Authorization: Bearer ' . $userToken;
        }
        if (!function_exists('curl_init')) {
            throw new RuntimeException('PHP cURL is required for Supabase.');
        }
        $request = curl_init($this->origin . $path);
        if ($payload !== null) {
            $headers[] = 'Content-Type: application/json';
            curl_setopt($request, CURLOPT_POSTFIELDS, json_encode((object) $payload, JSON_THROW_ON_ERROR));
        }
        curl_setopt_array($request, [
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_CONNECTTIMEOUT => 3,
            CURLOPT_TIMEOUT => 10,
        ]);
        try {
            $body = curl_exec($request);
            $status = curl_getinfo($request, CURLINFO_RESPONSE_CODE);
            if ($body === false || $status < 200 || $status >= 300) {
                $errInfo = is_string($body) ? json_decode($body, true) : null;
                $pgCode = is_array($errInfo) ? (string) ($errInfo['code'] ?? '') : '';
                $pgMsg = is_array($errInfo) ? (string) ($errInfo['message'] ?? '') : '';
                if ($status === 401 || $status === 403 || $pgCode === '42501') {
                    throw new RuntimeException('Access denied (HTTP ' . $status . ').', 403);
                }
                throw new RuntimeException(
                    $pgMsg !== '' ? ('Supabase RPC error: ' . $pgMsg) : ('Supabase request failed (HTTP ' . $status . ').'),
                    $status > 0 ? $status : 500
                );
            }
            if ($body === '' || $body === 'null') {
                return [];
            }
            $rows = json_decode($body, true, 512, JSON_THROW_ON_ERROR);
            if (!is_array($rows)) {
                throw new UnexpectedValueException('Unexpected Supabase response.');
            }
            return $rows;
        } finally {
            curl_close($request);
        }
    }
}
