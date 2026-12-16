<?php
declare(strict_types=1);

/**
 * Server-only privileged Supabase transport restricted strictly to allowlisted
 * Phase 3 & Phase 4 Kiosk/VNPay/Storage/Gallery RPCs. Never send sb_secret_* in Authorization Bearer.
 */
class SupabaseServiceClient
{
    private const ALLOWED_RPCS = [
        'kiosk_resolve_context',
        'kiosk_get_catalog',
        'kiosk_create_order',
        'kiosk_retry_payment',
        'kiosk_get_order_status',
        'kiosk_update_session_state',
        'process_vnpay_ipn',
        'record_payment_anomaly',
        'get_payment_return_view',
        // Phase 4 RPCs
        'kiosk_get_active_session',
        'kiosk_get_session_progress',
        'kiosk_prepare_upload_slot',
        'kiosk_confirm_media_upload',
        'kiosk_finalize_session',
        'kiosk_handoff_recovery',
        'kiosk_mark_media_missing',
        'gallery_resolve_token',
        'gallery_social_consent',
        'cleanup_list_expired_collections',
        'cleanup_mark_collection_cleaned',
    ];

    private string $origin;
    private string $secretKey;

    public function __construct(string $origin, string $secretKey)
    {
        if (!preg_match('~^https://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?/?$~iD', $origin)
            || !preg_match('/^sb_secret_[A-Za-z0-9_-]+$/D', $secretKey)) {
            throw new InvalidArgumentException('Supabase service configuration is missing or invalid.');
        }
        $this->origin = rtrim($origin, '/');
        $this->secretKey = $secretKey;
    }

    public static function fromEnvironment(?array $settings = null): self
    {
        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        return new self($settings['SUPABASE_URL'] ?? '', $settings['SUPABASE_SECRET_KEY'] ?? '');
    }

    public function rpc(string $function, array $params = []): array
    {
        if (!in_array($function, self::ALLOWED_RPCS, true)) {
            throw new InvalidArgumentException('RPC not allowed for service client.');
        }
        return $this->request('/rest/v1/rpc/' . $function, $params);
    }

    protected function request(string $path, array $payload): array
    {
        if (!function_exists('curl_init')) {
            throw new RuntimeException('PHP cURL is required for Supabase.');
        }
        $headers = [
            'Accept: application/json',
            'Content-Type: application/json',
            'apikey: ' . $this->secretKey,
        ];
        $request = curl_init($this->origin . $path);
        curl_setopt_array($request, [
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_POSTFIELDS => json_encode((object) $payload, JSON_THROW_ON_ERROR),
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_CONNECTTIMEOUT => 3,
            CURLOPT_TIMEOUT => 10,
        ]);
        try {
            $body = curl_exec($request);
            $status = curl_getinfo($request, CURLINFO_RESPONSE_CODE);
            if ($body === false || $status < 200 || $status >= 300) {
                throw new RuntimeException('Supabase service request failed (HTTP ' . $status . ').');
            }
            if ($body === '' || $body === 'null') {
                return [];
            }
            $decoded = json_decode($body, true, 512, JSON_THROW_ON_ERROR);
            if (!is_array($decoded)) {
                throw new UnexpectedValueException('Unexpected Supabase service response.');
            }
            return $decoded;
        } finally {
            curl_close($request);
        }
    }
}
