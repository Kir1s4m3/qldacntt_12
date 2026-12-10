<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/bootstrap.php';

// Tiny valid 2x2 PNG binary (69 bytes, generated cleanly via GD or raw valid PNG bytes).
$validPng = base64_decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAADklEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
);
if (!is_string($validPng) || strlen($validPng) < 64) {
    throw new RuntimeException('Failed to construct PNG fixture.');
}

// 1. PhotoValidator tests
$meta = PhotoValidator::validate($validPng);
if ($meta['mime_type'] !== 'image/png' || $meta['width'] !== 2 || $meta['height'] !== 2 || strlen($meta['sha256']) !== 64) {
    throw new RuntimeException('Expected valid PNG metadata.');
}

$invalidPayloads = [
    '',
    'not-an-image-at-all-but-long-enough-string-to-pass-64-bytes-length-check-1234567890',
    str_repeat("\x00", 128),
];
foreach ($invalidPayloads as $bad) {
    $threw = false;
    try {
        PhotoValidator::validate($bad);
    } catch (InvalidArgumentException $e) {
        $threw = true;
    }
    if (!$threw) {
        throw new RuntimeException('Expected PhotoValidator to reject invalid payload.');
    }
}

// 2. SupabaseStorageClient validation (object path traversal & sb_secret check)
$storage = new SupabaseStorageClient('https://test.invalid', 'sb_secret_fixture_123');
$validPath = '00000000-0000-4000-8000-000000000001/0';
if (SupabaseStorageClient::validateObjectPath($validPath) !== $validPath) {
    throw new RuntimeException('Expected valid UUID/slot object path.');
}

$invalidStorageCases = [
    fn() => new SupabaseStorageClient('http://test.invalid', 'sb_secret_fixture'),
    fn() => new SupabaseStorageClient('https://test.invalid', 'sb_publishable_fixture'),
    fn() => SupabaseStorageClient::validateObjectPath('../etc/passwd'),
    fn() => SupabaseStorageClient::validateObjectPath('00000000-0000-4000-8000-000000000001/final'),
    fn() => SupabaseStorageClient::validateObjectPath('not-a-uuid/0'),
    fn() => $storage->uploadObject('bad/path', $validPng, 'image/png'),
    fn() => $storage->uploadObject($validPath, $validPng, 'image/svg+xml'),
];
foreach ($invalidStorageCases as $case) {
    $threw = false;
    try {
        $case();
    } catch (InvalidArgumentException $e) {
        $threw = true;
    }
    if (!$threw) {
        throw new RuntimeException('Expected SupabaseStorageClient to reject invalid input.');
    }
}

// 3. SupabaseServiceClient Phase 4 RPC allowlist
$service = new SupabaseServiceClient('https://test.invalid', 'sb_secret_fixture_123');
$threw = false;
try {
    $service->rpc('reissue_gallery_link', []);
} catch (InvalidArgumentException $e) {
    $threw = true;
}
if (!$threw) {
    throw new RuntimeException('Service client must not allow authenticated-only RBAC RPCs.');
}

// 4. ServerSettings::isDirectLocalRequest (blocks Ngrok/proxy demo mode) & publicBaseUrl
$_SERVER['REMOTE_ADDR'] = '127.0.0.1';
$_SERVER['HTTP_HOST'] = 'localhost';
unset($_SERVER['HTTP_X_FORWARDED_FOR'], $_SERVER['HTTP_X_FORWARDED_HOST'], $_SERVER['HTTP_X_FORWARDED_PROTO'], $_SERVER['HTTP_FORWARDED']);
if (!ServerSettings::isDirectLocalRequest()) {
    throw new RuntimeException('Expected direct localhost request to be true.');
}

$_SERVER['HTTP_X_FORWARDED_PROTO'] = 'https';
if (ServerSettings::isDirectLocalRequest()) {
    throw new RuntimeException('Expected Ngrok/proxied request with X-Forwarded-Proto to reject demo mode.');
}

$_SERVER['HTTP_HOST'] = 'demo.ngrok-free.app';
unset($_SERVER['HTTP_X_FORWARDED_PROTO']);
if (ServerSettings::isDirectLocalRequest()) {
    throw new RuntimeException('Expected non-localhost Host header to reject demo mode.');
}

if (ServerSettings::publicBaseUrl(['APP_URL' => 'https://example.ngrok-free.app/']) !== 'https://example.ngrok-free.app') {
    throw new RuntimeException('Expected publicBaseUrl to strip trailing slash from APP_URL.');
}

// 5. CLI cleanup script tests (--dry-run and --execute)
require dirname(__DIR__) . '/scripts/cleanup-expired-photos.php';

$cleanupMockService = new class('https://test.invalid', 'sb_secret_fixture_123') extends SupabaseServiceClient {
    public array $calls = [];
    public function rpc(string $function, array $params = []): array
    {
        $this->calls[] = [$function, $params];
        if ($function === 'cleanup_list_expired_collections') {
            return [[
                'collection_id' => '00000000-0000-4000-8000-000000000099',
                'session_code' => 'PR-EXP-01',
                'expires_at' => '2026-01-01T00:00:00Z',
                'object_paths' => [
                    '00000000-0000-4000-8000-000000000099/0',
                    '00000000-0000-4000-8000-000000000099/1',
                ],
            ]];
        }
        if ($function === 'cleanup_mark_collection_cleaned') {
            return [['ok' => true]];
        }
        return [];
    }
};

$cleanupMockStorage = new class('https://test.invalid', 'sb_secret_fixture_123') extends SupabaseStorageClient {
    public array $deleted = [];
    public function deleteObjects(array $objectPaths): void
    {
        $this->deleted[] = $objectPaths;
    }
};

ob_start();
$exitDry = runExpiredPhotoCleanup(['cleanup-expired-photos.php', '--limit=10'], ['APP_URL' => 'http://localhost'], $cleanupMockService, $cleanupMockStorage);
$dryOutput = ob_get_clean();
if ($exitDry !== 0 || count($cleanupMockService->calls) !== 1 || $cleanupMockService->calls[0][1]['p_limit'] !== 10 || $cleanupMockStorage->deleted !== [] || !str_contains((string) $dryOutput, '[DRY-RUN]')) {
    throw new RuntimeException('Expected --dry-run cleanup to list expired collections without deleting or marking.');
}

$cleanupMockService->calls = [];
ob_start();
$exitExec = runExpiredPhotoCleanup(['cleanup-expired-photos.php', '--execute'], ['APP_URL' => 'http://localhost'], $cleanupMockService, $cleanupMockStorage);
$execOutput = ob_get_clean();
if ($exitExec !== 0 || count($cleanupMockService->calls) !== 2 || $cleanupMockService->calls[1][0] !== 'cleanup_mark_collection_cleaned' || count($cleanupMockStorage->deleted) !== 1 || count($cleanupMockStorage->deleted[0]) !== 2 || !str_contains((string) $execOutput, '[EXECUTE]')) {
    throw new RuntimeException('Expected --execute cleanup to delete objects and mark collection cleaned.');
}

// 6. Storage integrity verification unit tests (MIME, byte size, SHA-256 checksum)
$integrityMock = new class('https://test.invalid', 'sb_secret_fixture_123', $validPng) extends SupabaseStorageClient {
    public ?array $mockInfo = null;
    public ?string $mockBytes = null;
    public function __construct(string $origin, string $secretKey, string $png)
    {
        parent::__construct($origin, $secretKey);
        $this->mockBytes = $png;
        $this->mockInfo = [
            'size' => strlen($png),
            'metadata' => ['mimetype' => 'image/png', 'size' => strlen($png)],
        ];
    }
    public function verifyObject(string $objectPath): ?array
    {
        self::validateObjectPath($objectPath);
        return $this->mockInfo;
    }
    public function downloadObject(string $objectPath): ?string
    {
        self::validateObjectPath($objectPath);
        return $this->mockBytes;
    }
};

$parsedMeta = SupabaseStorageClient::extractObjectMetadata($integrityMock->mockInfo);
if ($parsedMeta['size'] !== strlen($validPng) || $parsedMeta['mime_type'] !== 'image/png') {
    throw new RuntimeException('Expected extractObjectMetadata to parse nested Storage metadata.');
}
$validSha = hash('sha256', $validPng);
$okCheck = $integrityMock->verifyObjectIntegrity($validPath, 'image/png', strlen($validPng), $validSha, true);
if (!$okCheck['ok'] || $okCheck['reason'] !== 'ok') {
    throw new RuntimeException('Expected matching PNG to pass verifyObjectIntegrity.');
}

// 1-byte tamper with identical length & MIME must fail checksum_mismatch
$tampered = $validPng;
$tampered[strlen($tampered) - 1] = chr((ord($tampered[strlen($tampered) - 1]) + 1) % 256);
$integrityMock->mockBytes = $tampered;
$tamperCheck = $integrityMock->verifyObjectIntegrity($validPath, 'image/png', strlen($validPng), $validSha, true);
if ($tamperCheck['ok'] || $tamperCheck['reason'] !== 'checksum_mismatch') {
    throw new RuntimeException('Expected verifyObjectIntegrity to detect SHA-256 mismatch with identical size.');
}

// Wrong size metadata
$integrityMock->mockBytes = $validPng;
$integrityMock->mockInfo = ['size' => strlen($validPng) + 5, 'contentType' => 'image/png'];
$sizeCheck = $integrityMock->verifyObjectIntegrity($validPath, 'image/png', strlen($validPng), $validSha, true);
if ($sizeCheck['ok'] || $sizeCheck['reason'] !== 'size_mismatch') {
    throw new RuntimeException('Expected verifyObjectIntegrity to detect size_mismatch.');
}

// Wrong MIME metadata
$integrityMock->mockInfo = ['size' => strlen($validPng), 'contentType' => 'image/jpeg'];
$mimeCheck = $integrityMock->verifyObjectIntegrity($validPath, 'image/png', strlen($validPng), $validSha, true);
if ($mimeCheck['ok'] || $mimeCheck['reason'] !== 'mime_mismatch') {
    throw new RuntimeException('Expected verifyObjectIntegrity to detect mime_mismatch.');
}

// Missing object
$integrityMock->mockInfo = null;
$missingCheck = $integrityMock->verifyObjectIntegrity($validPath, 'image/png', strlen($validPng), $validSha, true);
if ($missingCheck['ok'] || $missingCheck['reason'] !== 'not_found') {
    throw new RuntimeException('Expected verifyObjectIntegrity to detect missing object.');
}

echo "PASS Phase 4 unit tests: PhotoValidator, SupabaseStorageClient integrity, service allowlist, Ngrok demo guard, APP_URL, CLI cleanup\n";
