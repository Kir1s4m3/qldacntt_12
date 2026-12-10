<?php
declare(strict_types=1);

/**
 * Server-only Supabase Storage client hard-locked to the private `customer-photos` bucket.
 * Passes sb_secret_* strictly in the `apikey` header (never in `Authorization: Bearer`).
 */
class SupabaseStorageClient
{
    public const BUCKET = 'customer-photos';
    private const ALLOWED_MIMES = ['image/jpeg', 'image/png', 'image/webp'];

    private string $origin;
    private string $secretKey;

    public function __construct(string $origin, string $secretKey)
    {
        if (!preg_match('~^https://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?/?$~iD', $origin)
            || !preg_match('/^sb_secret_[A-Za-z0-9_-]+$/D', $secretKey)) {
            throw new InvalidArgumentException('Supabase storage configuration is missing or invalid.');
        }
        $this->origin = rtrim($origin, '/');
        $this->secretKey = $secretKey;
    }

    public static function fromEnvironment(?array $settings = null): self
    {
        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        return new self($settings['SUPABASE_URL'] ?? '', $settings['SUPABASE_SECRET_KEY'] ?? '');
    }

    public static function validateObjectPath(string $objectPath): string
    {
        $clean = trim($objectPath);
        if (!preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/\d+$/iD', $clean)) {
            throw new InvalidArgumentException('Invalid customer-photos object path.');
        }
        return strtolower($clean);
    }

    public function uploadObject(string $objectPath, string $binary, string $mimeType): array
    {
        $path = self::validateObjectPath($objectPath);
        if (!in_array($mimeType, self::ALLOWED_MIMES, true) || $binary === '') {
            throw new InvalidArgumentException('Invalid image payload or MIME type.');
        }
        $response = $this->http(
            'POST',
            '/storage/v1/object/' . self::BUCKET . '/' . $path,
            $binary,
            ['Content-Type: ' . $mimeType, 'x-upsert: true']
        );
        if ($response['status'] < 200 || $response['status'] >= 300) {
            throw new RuntimeException('Storage upload failed (HTTP ' . $response['status'] . ').');
        }
        $decoded = json_decode($response['body'], true);
        return is_array($decoded) ? $decoded : ['Key' => self::BUCKET . '/' . $path];
    }

    public function verifyObject(string $objectPath): ?array
    {
        $path = self::validateObjectPath($objectPath);
        $response = $this->http('GET', '/storage/v1/object/info/' . self::BUCKET . '/' . $path);
        if ($response['status'] === 200) {
            $decoded = json_decode($response['body'], true);
            return is_array($decoded) ? $decoded : ['exists' => true];
        }
        if ($response['status'] === 400 || $response['status'] === 404) {
            return null;
        }
        throw new RuntimeException('Storage object verification failed (HTTP ' . $response['status'] . ').');
    }

    public function downloadObject(string $objectPath): ?string
    {
        $path = self::validateObjectPath($objectPath);
        $response = $this->http('GET', '/storage/v1/object/' . self::BUCKET . '/' . $path, null, ['Accept: */*']);
        if ($response['status'] === 200) {
            return $response['body'];
        }
        if ($response['status'] === 400 || $response['status'] === 404) {
            return null;
        }
        throw new RuntimeException('Storage object download failed (HTTP ' . $response['status'] . ').');
    }

    public static function extractObjectMetadata(array $info): array
    {
        $meta = is_array($info['metadata'] ?? null) ? $info['metadata'] : [];

        $rawSize = $info['size'] ?? $meta['size'] ?? $meta['contentLength'] ?? null;
        $size = is_numeric($rawSize) ? (int) $rawSize : null;

        $rawMime = (string) ($info['contentType'] ?? $info['content_type'] ?? $info['mime_type'] ?? $meta['mimetype'] ?? '');
        $mime = strtolower(trim(explode(';', $rawMime, 2)[0]));

        $rawSha = $info['sha256'] ?? $meta['sha256'] ?? null;
        $sha256 = is_string($rawSha) ? strtolower(trim($rawSha)) : null;
        if ($sha256 === '') {
            $sha256 = null;
        }

        return [
            'size' => $size,
            'mime_type' => $mime !== '' ? $mime : null,
            'sha256' => $sha256,
        ];
    }

    /**
     * Verifies object existence plus MIME, byte size, and SHA-256 against PostgreSQL metadata.
     *
     * @return array{ok:bool, reason:string, info:?array}
     */
    public function verifyObjectIntegrity(
        string $objectPath,
        ?string $expectedMime = null,
        ?int $expectedSize = null,
        ?string $expectedSha256 = null,
        bool $verifyChecksum = true
    ): array {
        $info = $this->verifyObject($objectPath);
        if ($info === null) {
            return ['ok' => false, 'reason' => 'not_found', 'info' => null];
        }

        $parsed = self::extractObjectMetadata($info);
        $normExpectedMime = $expectedMime !== null ? strtolower(trim(explode(';', $expectedMime, 2)[0])) : null;
        if ($normExpectedMime !== null && $normExpectedMime !== '' && $parsed['mime_type'] !== null && $parsed['mime_type'] !== $normExpectedMime) {
            return ['ok' => false, 'reason' => 'mime_mismatch', 'info' => $info];
        }

        if ($expectedSize !== null && $expectedSize > 0 && $parsed['size'] !== null && $parsed['size'] !== $expectedSize) {
            return ['ok' => false, 'reason' => 'size_mismatch', 'info' => $info];
        }

        $normExpectedSha = $expectedSha256 !== null ? strtolower(trim($expectedSha256)) : null;
        if ($normExpectedSha !== null && $normExpectedSha !== '') {
            if ($parsed['sha256'] !== null) {
                if ($parsed['sha256'] !== $normExpectedSha) {
                    return ['ok' => false, 'reason' => 'checksum_mismatch', 'info' => $info];
                }
            } elseif ($verifyChecksum) {
                $bytes = $this->downloadObject($objectPath);
                if ($bytes === null) {
                    return ['ok' => false, 'reason' => 'not_found', 'info' => null];
                }
                if ($expectedSize !== null && $expectedSize > 0 && strlen($bytes) !== $expectedSize) {
                    return ['ok' => false, 'reason' => 'size_mismatch', 'info' => $info];
                }
                if (hash('sha256', $bytes) !== $normExpectedSha) {
                    return ['ok' => false, 'reason' => 'checksum_mismatch', 'info' => $info];
                }
            }
        }

        return ['ok' => true, 'reason' => 'ok', 'info' => $info];
    }

    public function createSignedUrl(string $objectPath, int $expiresIn = 300, ?string $downloadName = null): string
    {
        $path = self::validateObjectPath($objectPath);
        $ttl = max(30, min($expiresIn, 900));
        $response = $this->http(
            'POST',
            '/storage/v1/object/sign/' . self::BUCKET . '/' . $path,
            json_encode(['expiresIn' => $ttl], JSON_THROW_ON_ERROR),
            ['Content-Type: application/json']
        );
        if ($response['status'] < 200 || $response['status'] >= 300) {
            throw new RuntimeException('Storage signed URL creation failed (HTTP ' . $response['status'] . ').');
        }
        $decoded = json_decode($response['body'], true, 512, JSON_THROW_ON_ERROR);
        $signedPath = (string) ($decoded['signedURL'] ?? $decoded['signedUrl'] ?? '');
        if ($signedPath === '') {
            throw new UnexpectedValueException('Missing signedURL in Storage response.');
        }
        if (!str_starts_with($signedPath, '/')) {
            $signedPath = '/' . $signedPath;
        }
        $url = str_starts_with($signedPath, '/storage/v1/')
            ? $this->origin . $signedPath
            : $this->origin . '/storage/v1' . $signedPath;

        if ($downloadName !== null && $downloadName !== '') {
            $safeName = preg_replace('/[^A-Za-z0-9._-]+/', '-', $downloadName) ?: 'photo.jpg';
            $url .= (str_contains($url, '?') ? '&' : '?') . 'download=' . rawurlencode($safeName);
        }
        return $url;
    }

    public function deleteObjects(array $objectPaths): void
    {
        $clean = [];
        foreach ($objectPaths as $item) {
            $clean[] = self::validateObjectPath((string) $item);
        }
        if ($clean === []) {
            return;
        }
        $response = $this->http(
            'DELETE',
            '/storage/v1/object/' . self::BUCKET,
            json_encode(['prefixes' => $clean], JSON_THROW_ON_ERROR),
            ['Content-Type: application/json']
        );
        if ($response['status'] < 200 || $response['status'] >= 300) {
            throw new RuntimeException('Storage delete failed (HTTP ' . $response['status'] . ').');
        }
    }

    protected function http(string $method, string $path, ?string $body = null, array $extraHeaders = []): array
    {
        if (!function_exists('curl_init')) {
            throw new RuntimeException('PHP cURL is required for Supabase Storage.');
        }
        $hasAccept = false;
        foreach ($extraHeaders as $hdr) {
            if (stripos($hdr, 'Accept:') === 0) {
                $hasAccept = true;
                break;
            }
        }
        $baseHeaders = ['apikey: ' . $this->secretKey];
        if (!$hasAccept) {
            array_unshift($baseHeaders, 'Accept: application/json');
        }
        $headers = array_merge($baseHeaders, $extraHeaders);

        $ch = curl_init($this->origin . $path);
        curl_setopt_array($ch, [
            CURLOPT_CUSTOMREQUEST => $method,
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_CONNECTTIMEOUT => 3,
            CURLOPT_TIMEOUT => 20,
        ]);
        if ($body !== null) {
            curl_setopt($ch, CURLOPT_POSTFIELDS, $body);
        }
        try {
            $respBody = curl_exec($ch);
            $status = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
            if ($respBody === false) {
                throw new RuntimeException('Supabase Storage network error.');
            }
            return ['status' => $status, 'body' => $respBody];
        } finally {
            curl_close($ch);
        }
    }
}
