<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/bootstrap.php';

$validPng = base64_decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAADklEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
);
$validPdf = "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n";

// 1. MediaAssetValidator unit tests
$pngMeta = MediaAssetValidator::validate($validPng, '../Khung Noel 2026!.png');
if ($pngMeta['mime_type'] !== 'image/png' || $pngMeta['extension'] !== 'png' || $pngMeta['file_name'] !== 'Khung-Noel-2026-.png') {
    throw new RuntimeException('Expected valid PNG normalization in MediaAssetValidator.');
}

$pdfMeta = MediaAssetValidator::validate($validPdf, 'huong_dan.pdf');
if ($pdfMeta['mime_type'] !== 'application/pdf' || $pdfMeta['extension'] !== 'pdf') {
    throw new RuntimeException('Expected valid PDF metadata in MediaAssetValidator.');
}

$invalidAssets = [
    fn() => MediaAssetValidator::validate('tiny', 'a.png'),
    fn() => MediaAssetValidator::validate('<svg xmlns="http://www.w3.org/2000/svg"></svg>', 'evil.svg'),
    fn() => MediaAssetValidator::validate($validPng, 'shell.php'),
    fn() => MediaAssetValidator::validate('<?php echo 1; ?>padding-padding', 'fake.png'),
    fn() => MediaAssetValidator::validate("%PDF-1.4\n1 0 obj", 'mismatch.png'),
];
foreach ($invalidAssets as $case) {
    $threw = false;
    try {
        $case();
    } catch (InvalidArgumentException $e) {
        $threw = true;
    }
    if (!$threw) {
        throw new RuntimeException('Expected MediaAssetValidator to reject unsafe asset.');
    }
}

// 2. Bucket isolation & x-upsert=false header checks in SupabaseStorageClient
$photoStorage = new SupabaseStorageClient('https://test.invalid', 'sb_secret_fixture_123', SupabaseStorageClient::BUCKET);
$mediaStorage = new SupabaseStorageClient('https://test.invalid', 'sb_secret_fixture_123', SupabaseStorageClient::MEDIA_BUCKET);

$validMediaPath = '00000000-0000-4000-8000-000000000010/00000000-0000-4000-8000-000000000099.png';
if (SupabaseStorageClient::validateMediaObjectPath($validMediaPath) !== $validMediaPath) {
    throw new RuntimeException('Expected valid media-library object path.');
}

$badCrossPaths = [
    fn() => new SupabaseStorageClient('https://test.invalid', 'sb_secret_fixture_123', 'other-bucket'),
    fn() => $photoStorage->verifyObject($validMediaPath),
    fn() => $mediaStorage->verifyObject('00000000-0000-4000-8000-000000000001/0'),
    fn() => $mediaStorage->uploadObject('00000000-0000-4000-8000-000000000010/evil.svg', '<svg/>', 'image/svg+xml'),
    fn() => $photoStorage->uploadObject('00000000-0000-4000-8000-000000000001/0', $validPdf, 'application/pdf'),
];
foreach ($badCrossPaths as $case) {
    $threw = false;
    try {
        $case();
    } catch (InvalidArgumentException $e) {
        $threw = true;
    }
    if (!$threw) {
        throw new RuntimeException('Expected bucket path / MIME isolation to reject cross-bucket usage.');
    }
}

$upsertSpy = new class('https://test.invalid', 'sb_secret_fixture_123', SupabaseStorageClient::BUCKET) extends SupabaseStorageClient {
    public array $captured = [];
    public int $nextStatus = 200;
    public string $nextBody = '{}';
    protected function http(string $method, string $path, ?string $body = null, array $extraHeaders = []): array
    {
        $this->captured[] = ['method' => $method, 'path' => $path, 'headers' => $extraHeaders];
        return ['status' => $this->nextStatus, 'body' => $this->nextBody];
    }
};

$upsertSpy->uploadObject('00000000-0000-4000-8000-000000000001/0', $validPng, 'image/png');
if (!in_array('x-upsert: false', $upsertSpy->captured[0]['headers'], true)) {
    throw new RuntimeException('Expected uploadObject default header x-upsert: false.');
}

$upsertSpy->nextStatus = 409;
$upsertSpy->nextBody = '{"error":"Duplicate","message":"The resource already exists"}';
$conflictCode = 0;
try {
    $upsertSpy->uploadObject('00000000-0000-4000-8000-000000000001/0', $validPng, 'image/png', false);
} catch (RuntimeException $e) {
    $conflictCode = $e->getCode();
}
if ($conflictCode !== 409) {
    throw new RuntimeException('Expected x-upsert=false conflict to throw code 409.');
}

$upsertSpy->nextStatus = 200;
$upsertSpy->uploadObject('00000000-0000-4000-8000-000000000001/0', $validPng, 'image/png', true);
if (!in_array('x-upsert: true', $upsertSpy->captured[2]['headers'], true)) {
    throw new RuntimeException('Expected explicit upsert=true to send x-upsert: true.');
}

echo "PASS Phase 5 unit tests: MediaAssetValidator, bucket isolation, x-upsert=false & 409 conflict guard\n";
