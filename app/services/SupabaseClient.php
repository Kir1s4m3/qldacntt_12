<?php
declare(strict_types=1);

/** Read-only PostgREST transport. Configuration is loaded only on explicit use. */
final class SupabaseClient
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
        return new self((string) getenv('SUPABASE_URL'), (string) getenv('SUPABASE_PUBLISHABLE_KEY'));
    }

    public function select(string $table, array $query = [], ?string $userToken = null): array
    {
        if (!preg_match('/^[a-z][a-z0-9_]*$/D', $table)) {
            throw new InvalidArgumentException('Invalid table name.');
        }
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
        $url = $this->origin . '/rest/v1/' . $table . '?' . http_build_query($query, '', '&', PHP_QUERY_RFC3986);
        $request = curl_init($url);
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
                throw new RuntimeException('Supabase request failed (HTTP ' . $status . ').');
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
