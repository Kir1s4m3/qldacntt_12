<?php
declare(strict_types=1);

/**
 * Server-only Supabase Storage client hard-locked to `customer-photos` or `media-library`.
 * Passes sb_secret_* strictly in the `apikey` header (never in `Authorization: Bearer`).
 */
class SupabaseStorageClient
{
    public const BUCKET = 'customer-photos';
    public const MEDIA_BUCKET = 'media-library';
    private const ALLOWED_BUCKETS = [self::BUCKET, self::MEDIA_BUCKET];
    private const ALLOWED_PHOTO_MIMES = ['image/jpeg', 'image/png', 'image/webp'];
    private const ALLOWED_MEDIA_MIMES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf', 'video/mp4'];

    private string $origin;
    private string $secretKey;
    private string $bucket;

    public function __construct(string $origin, string $secretKey, string $bucket = self::BUCKET)
    {
        if (!preg_match('~^https://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?/?$~iD', $origin)
            || !preg_match('/^sb_secret_[A-Za-z0-9_-]+$/D', $secretKey)) {
            throw new InvalidArgumentException('Supabase storage configuration is missing or invalid.');
        }
        if (!in_array($bucket, self::ALLOWED_BUCKETS, true)) {
            throw new InvalidArgumentException('Storage bucket not allowed.');
        }
        $this->origin = rtrim($origin, '/');
        $this->secretKey = $secretKey;
        $this->bucket = $bucket;
    }

    public static function fromEnvironment(?array $settings = null): self
    {
        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        return new self($settings['SUPABASE_URL'] ?? '', $settings['SUPABASE_SECRET_KEY'] ?? '', self::BUCKET);
    }

    public static function forMediaLibrary(?array $settings = null): self
    {
        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        return new self($settings['SUPABASE_URL'] ?? '', $settings['SUPABASE_SECRET_KEY'] ?? '', self::MEDIA_BUCKET);
    }

    public function getBucket(): string
    {
        return $this->bucket;
    }

    public static function validateObjectPath(string $objectPath): string
    {
        $clean = trim($objectPath);
        if (!preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/\d+$/iD', $clean)) {
            throw new InvalidArgumentException('Invalid customer-photos object path.');
        }
        return strtolower($clean);
    }

    public static function validateMediaObjectPath(string $objectPath): string
    {
        $clean = trim($objectPath);
        if (!preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|jpeg|png|webp|pdf|mp4)$/iD', $clean)) {
            throw new InvalidArgumentException('Invalid media-library object path.');
        }
        return strtolower($clean);
    }

    private function assertBucketPath(string $objectPath): string
    {
        return $this->bucket === self::MEDIA_BUCKET
            ? self::validateMediaObjectPath($objectPath)
            : self::validateObjectPath($objectPath);
    }

    private function allowedMimes(): array
    {
        return $this->bucket === self::MEDIA_BUCKET
            ? self::ALLOWED_MEDIA_MIMES
            : self::ALLOWED_PHOTO_MIMES;
    }

    public function uploadObject(string $objectPath, string $binary, string $mimeType, bool $upsert = false): array
    {
        $path = $this->assertBucketPath($objectPath);
        if (!in_array($mimeType, $this->allowedMimes(), true) || $binary === '') {
            throw new InvalidArgumentException('Invalid payload or MIME type for bucket.');
        }
        $response = $this->http(
            'POST',
            '/storage/v1/object/' . $this->bucket . '/' . $path,
            $binary,
            ['Content-Type: ' . $mimeType, 'x-upsert: ' . ($upsert ? 'true' : 'false')]
        );
        if (!$upsert && ($response['status'] === 409 || ($response['status'] === 400 && stripos($response['body'], 'already exists') !== false))) {
            throw new RuntimeException('storage_object_exists', 409);
        }
        if ($response['status'] < 200 || $response['status'] >= 300) {
            throw new RuntimeException('Storage upload failed (HTTP ' . $response['status'] . ').');
        }
        $decoded = json_decode($response['body'], true);
        return is_array($decoded) ? $decoded : ['Key' => $this->bucket . '/' . $path];
    }

    public function verifyObject(string $objectPath): ?array
    {
        $path = $this->assertBucketPath($objectPath);
        $response = $this->http('GET', '/storage/v1/object/info/' . $this->bucket . '/' . $path);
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
        $path = $this->assertBucketPath($objectPath);
        $response = $this->http('GET', '/storage/v1/object/' . $this->bucket . '/' . $path, null, ['Accept: */*']);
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
        $path = $this->assertBucketPath($objectPath);
        $ttl = max(30, min($expiresIn, 900));
        $response = $this->http(
            'POST',
            '/storage/v1/object/sign/' . $this->bucket . '/' . $path,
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
            $safeName = preg_replace('/[^A-Za-z0-9._-]+/', '-', $downloadName) ?: 'asset';
            $url .= (str_contains($url, '?') ? '&' : '?') . 'download=' . rawurlencode($safeName);
        }
        return $url;
    }

    public function deleteObjects(array $objectPaths): void
    {
        $clean = [];
        foreach ($objectPaths as $item) {
            $clean[] = $this->assertBucketPath((string) $item);
        }
        if ($clean === []) {
            return;
        }
        $response = $this->http(
            'DELETE',
            '/storage/v1/object/' . $this->bucket,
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
