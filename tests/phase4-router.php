<?php
declare(strict_types=1);

if (PHP_SAPI !== 'cli-server') {
    http_response_code(404);
    exit;
}

require dirname(__DIR__) . '/app/bootstrap.php';

final class Phase4FixtureStorageClient extends SupabaseStorageClient
{
    private string $storageDir;
    private string $originBase;

    public function __construct(string $storageDir, string $originBase)
    {
        parent::__construct('https://fixture.invalid', 'sb_secret_fixture_only');
        $this->storageDir = $storageDir;
        $this->originBase = rtrim($originBase, '/');
        if (!is_dir($this->storageDir)) {
            mkdir($this->storageDir, 0777, true);
        }
    }

    public function uploadObject(string $objectPath, string $binary, string $mimeType, bool $upsert = false): array
    {
        $clean = self::validateObjectPath($objectPath);
        $target = $this->storageDir . '/' . str_replace('/', '_', $clean);
        if (!$upsert && is_file($target)) {
            throw new RuntimeException('storage_object_exists', 409);
        }
        file_put_contents($target, $binary);
        file_put_contents($target . '.meta.json', json_encode(['mime_type' => $mimeType, 'size' => strlen($binary)]));
        return ['Key' => self::BUCKET . '/' . $clean];
    }

    public function verifyObject(string $objectPath): ?array
    {
        $clean = self::validateObjectPath($objectPath);
        $target = $this->storageDir . '/' . str_replace('/', '_', $clean);
        if (!is_file($target)) {
            return null;
        }
        $meta = @json_decode((string) @file_get_contents($target . '.meta.json'), true);
        return is_array($meta) ? $meta : ['size' => filesize($target)];
    }

    public function downloadObject(string $objectPath): ?string
    {
        $clean = self::validateObjectPath($objectPath);
        $target = $this->storageDir . '/' . str_replace('/', '_', $clean);
        if (!is_file($target)) {
            return null;
        }
        $data = @file_get_contents($target);
        return is_string($data) ? $data : null;
    }

    public function createSignedUrl(string $objectPath, int $expiresIn = 300, ?string $downloadName = null): string
    {
        $clean = self::validateObjectPath($objectPath);
        $url = $this->originBase . '/__mock/storage-object?path=' . rawurlencode($clean);
        if ($downloadName !== null && $downloadName !== '') {
            $url .= '&download=' . rawurlencode($downloadName);
        }
        return $url;
    }

    public function deleteObjects(array $objectPaths): void
    {
        foreach ($objectPaths as $item) {
            $clean = self::validateObjectPath((string) $item);
            $target = $this->storageDir . '/' . str_replace('/', '_', $clean);
            if (is_file($target)) {
                @unlink($target);
            }
            if (is_file($target . '.meta.json')) {
                @unlink($target . '.meta.json');
            }
        }
    }
}

final class Phase4FixtureServiceClient extends SupabaseServiceClient
{
    private string $stateFile;

    public function __construct(string $stateFile)
    {
        parent::__construct('https://fixture.invalid', 'sb_secret_fixture_only');
        $this->stateFile = $stateFile;
    }

    protected function request(string $path, array $payload): array
    {
        $fn = basename($path);
        $state = $this->loadState();
        $res = $this->dispatch($fn, $payload, $state);
        $this->saveState($state);
        return $res;
    }

    public function loadState(): array
    {
        if (!is_file($this->stateFile)) {
            $init = [
                'tokens' => [
                    hash('sha256', str_repeat('a', 64)) => ['booth_id' => 'booth-a', 'booth_code' => 'K02', 'booth_name' => 'Máy chụp K02', 'branch_name' => 'Cơ sở thử nghiệm', 'operational_status' => 'ready'],
                    hash('sha256', str_repeat('b', 64)) => ['booth_id' => 'booth-b', 'booth_code' => 'K03', 'booth_name' => 'Máy chụp K03', 'branch_name' => 'Cơ sở thử nghiệm', 'operational_status' => 'ready'],
                ],
                'orders' => [],
                'attempts' => [],
                'sessions' => [],
                'collections' => [],
                'files' => [],
                'links' => [],
                'prints' => [],
                'audit_logs' => [],
                'force_handoff_fail' => false,
                'drop_next_finalize' => false,
            ];
            file_put_contents($this->stateFile, json_encode($init, JSON_THROW_ON_ERROR));
        }
        return json_decode((string) file_get_contents($this->stateFile), true, 512, JSON_THROW_ON_ERROR);
    }

    public function saveState(array $state): void
    {
        file_put_contents($this->stateFile, json_encode($state, JSON_THROW_ON_ERROR));
    }

    private function computeProgress(array $state, string $colId): array
    {
        $files = array_values(array_filter($state['files'], static fn(array $f): bool => $f['collection_id'] === $colId));
        usort($files, static fn(array $a, array $b): int => $a['position'] <=> $b['position']);
        $req = count($files);
        $stored = 0;
        $missing = [];
        foreach ($files as $f) {
            if ($f['state'] === 'stored') {
                $stored++;
            } else {
                $missing[] = $f['slot'];
            }
        }
        $col = $state['collections'][$colId];
        $status = $stored === $req && $req > 0
            ? 'complete'
            : (($col['recovery_issue'] || $col['first_completed_at'] || array_filter($files, static fn($f) => $f['state'] === 'missing')) ? 'needs_attention' : 'syncing');
        return [$files, $req, $stored, $missing, $status];
    }

    private function dispatch(string $fn, array $p, array &$state): array
    {
        $tokenHash = (string) ($p['p_token_hash'] ?? '');
        $booth = $state['tokens'][$tokenHash] ?? null;

        if ($fn === 'kiosk_resolve_context') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $activeSess = null;
            foreach ($state['sessions'] as $s) {
                if ($s['booth_id'] === $booth['booth_id'] && in_array($s['status'], ['granted', 'capturing', 'syncing'], true)) {
                    $activeSess = $s;
                }
            }
            return ['ok' => true] + $booth + [
                'has_active_session' => $activeSess !== null,
                'active_session_code' => $activeSess['code'] ?? null,
                'active_session_status' => $activeSess['status'] ?? null,
            ];
        }

        if ($fn === 'kiosk_get_catalog') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $ctx = $this->dispatch('kiosk_resolve_context', $p, $state);
            return [
                'ok' => true,
                'booth' => $ctx,
                'filters' => [
                    ['id' => 'classic', 'code' => '01', 'name' => 'Classic', 'description' => 'Tự nhiên', 'filter' => 'none'],
                ],
                'packages' => [
                    ['id' => 'strip', 'package_code' => 'STRIP_4', 'frame_code' => 'strip', 'name' => 'Khung nhỏ', 'description' => '4 khoảnh khắc', 'price' => 80000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 4, 'deliver_shots' => true],
                    ['id' => 'grid', 'package_code' => 'GRID_4', 'frame_code' => 'grid', 'name' => 'Khung lớn', 'description' => '5 khoảnh khắc', 'price' => 100000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 5, 'deliver_shots' => true],
                    ['id' => 'final_only', 'package_code' => 'FINAL_ONLY', 'frame_code' => 'final_only', 'name' => 'Chỉ ảnh ghép', 'description' => '1 ảnh ghép', 'price' => 60000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 4, 'deliver_shots' => false],
                ],
            ];
        }

        if ($fn === 'kiosk_create_order') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $pkgs = [
                'STRIP_4' => ['price' => 80000, 'name' => 'Khung nhỏ', 'frame' => 'strip', 'deliver_shots' => true],
                'GRID_4' => ['price' => 100000, 'name' => 'Khung lớn', 'frame' => 'grid', 'deliver_shots' => true],
                'FINAL_ONLY' => ['price' => 60000, 'name' => 'Chỉ ảnh ghép', 'frame' => 'final_only', 'deliver_shots' => false],
            ];
            $pkgCode = (string) ($p['p_package_code'] ?? '');
            if (!isset($pkgs[$pkgCode])) {
                return ['ok' => false, 'error' => 'invalid_package'];
            }
            $copies = (int) ($p['p_print_copies'] ?? 2);
            $amount = $pkgs[$pkgCode]['price'] + max(0, $copies - 2) * 20000;
            $orderCode = (string) $p['p_order_code'];
            $merchantRef = (string) $p['p_merchant_ref'];
            $expiresAt = gmdate(DateTimeInterface::ATOM, time() + 900);

            $state['orders'][$orderCode] = [
                'code' => $orderCode,
                'booth_id' => $booth['booth_id'],
                'booth_code' => $booth['booth_code'],
                'booth_name' => $booth['booth_name'],
                'branch_name' => $booth['branch_name'],
                'amount_vnd' => $amount,
                'print_copies' => $copies,
                'status' => 'pending_payment',
                'package_code' => $pkgCode,
                'package_name' => $pkgs[$pkgCode]['name'],
                'frame_code' => $pkgs[$pkgCode]['frame'],
                'filter_code' => (string) $p['p_filter_code'],
                'filter_name' => 'Classic',
                'css_filter' => 'none',
                'capture_count' => $pkgCode === 'GRID_4' ? 5 : 4,
                'deliver_shots' => $pkgs[$pkgCode]['deliver_shots'],
                'expires_at' => $expiresAt,
            ];
            $state['attempts'][$merchantRef] = [
                'order_code' => $orderCode,
                'merchant_reference' => $merchantRef,
                'amount_vnd' => $amount,
                'status' => 'pending',
                'expires_at' => $expiresAt,
            ];
            return ['ok' => true, 'order_code' => $orderCode, 'merchant_reference' => $merchantRef, 'amount_vnd' => $amount, 'print_copies' => $copies, 'expires_at' => $expiresAt] + $state['orders'][$orderCode];
        }

        if ($fn === 'kiosk_get_order_status') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $orderCode = (string) $p['p_order_code'];
            $order = $state['orders'][$orderCode] ?? null;
            if (!$order || $order['booth_id'] !== $booth['booth_id']) {
                return ['ok' => false, 'error' => 'order_not_found'];
            }
            $att = null;
            foreach ($state['attempts'] as $a) {
                if ($a['order_code'] === $orderCode) {
                    $att = $a;
                }
            }
            $sess = $state['sessions'][$orderCode] ?? null;
            return ['ok' => true, 'order_code' => $orderCode, 'order_status' => $order['status'], 'amount_vnd' => $order['amount_vnd'], 'print_copies' => $order['print_copies'], 'attempt' => $att, 'session' => $sess];
        }

        if ($fn === 'process_vnpay_ipn') {
            $ref = (string) $p['p_merchant_ref'];
            if (!isset($state['attempts'][$ref])) {
                return ['rsp_code' => '01', 'message' => 'Order not found'];
            }
            $att = &$state['attempts'][$ref];
            $orderCode = $att['order_code'];
            $order = &$state['orders'][$orderCode];
            if ((int) $p['p_amount_vnd'] !== (int) $att['amount_vnd']) {
                return ['rsp_code' => '04', 'message' => 'Invalid amount'];
            }
            if ($att['status'] !== 'pending') {
                return ['rsp_code' => '02', 'message' => 'Order already confirmed'];
            }
            if ($p['p_response_code'] === '00' && $p['p_txn_status'] === '00') {
                $att['status'] = 'paid';
                $order['status'] = 'paid';
                if (!isset($state['sessions'][$orderCode])) {
                    $sessCode = 'SS-FIX4-' . (count($state['sessions']) + 1);
                    $colId = sprintf('00000000-0000-4000-8000-%012d', count($state['collections']) + 1);
                    $state['sessions'][$orderCode] = [
                        'code' => $sessCode,
                        'order_code' => $orderCode,
                        'booth_id' => $order['booth_id'],
                        'status' => 'granted',
                        'collection_id' => $colId,
                        'issued_at' => gmdate(DateTimeInterface::ATOM),
                        'capture_started_at' => null,
                        'completed_at' => null,
                    ];
                    $state['collections'][$colId] = [
                        'id' => $colId,
                        'session_code' => $sessCode,
                        'order_code' => $orderCode,
                        'frame_color' => '#ffffff',
                        'caption' => '',
                        'first_completed_at' => null,
                        'expires_at' => null,
                        'expired_cleaned_at' => null,
                        'recovery_issue' => null,
                    ];
                    $shots = $order['deliver_shots'] ? $order['capture_count'] : 0;
                    for ($i = 0; $i <= $shots; $i++) {
                        $slot = $i === 0 ? 'final' : 'shot_' . $i;
                        $state['files'][$colId . '/' . $slot] = [
                            'collection_id' => $colId,
                            'position' => $i,
                            'slot' => $slot,
                            'state' => 'pending',
                            'bucket' => 'customer-photos',
                            'object_path' => $colId . '/' . $i,
                            'mime_type' => null,
                            'byte_size' => null,
                            'sha256' => null,
                            'verified_at' => null,
                        ];
                    }
                }
                return ['rsp_code' => '00', 'message' => 'Confirm Success', 'session_code' => $state['sessions'][$orderCode]['code']];
            }
            $att['status'] = 'failed';
            return ['rsp_code' => '00', 'message' => 'Confirm Success'];
        }

        if ($fn === 'kiosk_update_session_state') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            $action = (string) $p['p_action'];
            foreach ($state['sessions'] as $ordCode => &$s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    if ($action === 'start') {
                        $s['status'] = 'capturing';
                        $s['capture_started_at'] ??= gmdate(DateTimeInterface::ATOM);
                    } elseif ($action === 'syncing') {
                        $s['status'] = 'syncing';
                        $s['capture_started_at'] ??= gmdate(DateTimeInterface::ATOM);
                    } elseif ($action === 'complete') {
                        [, , , $missing] = $this->computeProgress($state, $s['collection_id']);
                        if ($missing !== []) {
                            return ['ok' => false, 'error' => 'collection_incomplete'];
                        }
                        $s['status'] = 'completed';
                        $s['completed_at'] ??= gmdate(DateTimeInterface::ATOM);
                    }
                    return ['ok' => true, 'session_code' => $sessCode, 'status' => $s['status']];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_get_session_progress') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            foreach ($state['sessions'] as $ordCode => $s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    $col = $state['collections'][$s['collection_id']];
                    $ord = $state['orders'][$ordCode];
                    [$files, $req, $stored, $missing, $pStatus] = $this->computeProgress($state, $col['id']);
                    return [
                        'ok' => true,
                        'session_code' => $s['code'],
                        'session_status' => $s['status'],
                        'order' => $ord,
                        'collection_id' => $col['id'],
                        'frame_color' => $col['frame_color'],
                        'caption' => $col['caption'],
                        'first_completed_at' => $col['first_completed_at'],
                        'expires_at' => $col['expires_at'],
                        'expired_cleaned_at' => $col['expired_cleaned_at'],
                        'recovery_issue' => $col['recovery_issue'],
                        'required_files' => $req,
                        'stored_files' => $stored,
                        'missing_slots' => $missing,
                        'progress_status' => $pStatus,
                        'files' => $files,
                        'print_job' => $state['prints'][$s['code']] ?? null,
                    ];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_get_active_session') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $ctx = $this->dispatch('kiosk_resolve_context', $p, $state);
            if (empty($ctx['has_active_session'])) {
                return ['ok' => true, 'has_active_session' => false, 'booth' => $ctx];
            }
            return [
                'ok' => true,
                'has_active_session' => true,
                'booth' => $ctx,
                'progress' => $this->dispatch('kiosk_get_session_progress', ['p_token_hash' => $tokenHash, 'p_session_code' => $ctx['active_session_code']], $state),
            ];
        }

        if ($fn === 'kiosk_prepare_upload_slot') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            $slot = (string) $p['p_slot'];
            $reqSha = isset($p['p_sha256']) ? (string) $p['p_sha256'] : null;
            foreach ($state['sessions'] as $ordCode => $s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    if ($s['status'] === 'cancelled') {
                        return ['ok' => false, 'error' => 'session_cancelled'];
                    }
                    if ($state['orders'][$ordCode]['status'] !== 'paid') {
                        return ['ok' => false, 'error' => 'order_not_paid'];
                    }
                    $col = $state['collections'][$s['collection_id']];
                    if ($col['expired_cleaned_at'] !== null || ($col['expires_at'] !== null && strtotime($col['expires_at']) <= time())) {
                        return ['ok' => false, 'error' => 'collection_expired'];
                    }
                    $key = $s['collection_id'] . '/' . $slot;
                    if (!isset($state['files'][$key])) {
                        return ['ok' => false, 'error' => 'slot_not_entitled'];
                    }
                    $f = $state['files'][$key];
                    if ($f['state'] === 'stored' && $reqSha !== null && $reqSha !== '' && $f['sha256'] !== null && $f['sha256'] !== $reqSha) {
                        return ['ok' => false, 'error' => 'slot_already_stored'];
                    }
                    if ($f['state'] === 'missing' && $reqSha !== null && $reqSha !== '' && $f['sha256'] !== null && $f['sha256'] !== $reqSha) {
                        return ['ok' => false, 'error' => 'slot_checksum_mismatch'];
                    }
                    return [
                        'ok' => true,
                        'collection_id' => $s['collection_id'],
                        'position' => $f['position'],
                        'slot' => $slot,
                        'bucket' => 'customer-photos',
                        'object_path' => $f['object_path'],
                        'current_state' => $f['state'],
                        'current_sha256' => $f['sha256'],
                        'current_mime_type' => $f['mime_type'],
                        'current_byte_size' => $f['byte_size'],
                        'expires_at' => $col['expires_at'],
                    ];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_confirm_media_upload') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            $slot = (string) $p['p_slot'];
            $sha = (string) ($p['p_sha256'] ?? '');
            foreach ($state['sessions'] as $ordCode => $s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    if ($s['status'] === 'cancelled') {
                        return ['ok' => false, 'error' => 'session_cancelled'];
                    }
                    if ($state['orders'][$ordCode]['status'] !== 'paid') {
                        return ['ok' => false, 'error' => 'order_not_paid'];
                    }
                    $colId = $s['collection_id'];
                    $col = &$state['collections'][$colId];
                    if ($col['expired_cleaned_at'] !== null || ($col['expires_at'] !== null && strtotime($col['expires_at']) <= time())) {
                        return ['ok' => false, 'error' => 'collection_expired'];
                    }
                    $key = $colId . '/' . $slot;
                    if (!isset($state['files'][$key])) {
                        return ['ok' => false, 'error' => 'slot_not_entitled'];
                    }
                    $curState = $state['files'][$key]['state'];
                    $curSha = $state['files'][$key]['sha256'];
                    if ($curState === 'stored' && $curSha !== null && $curSha !== $sha) {
                        return ['ok' => false, 'error' => 'slot_already_stored'];
                    }
                    if ($curState === 'missing' && $curSha !== null && $curSha !== $sha) {
                        return ['ok' => false, 'error' => 'slot_checksum_mismatch'];
                    }
                    if ($curState !== 'stored') {
                        $state['files'][$key]['state'] = 'stored';
                        $state['files'][$key]['mime_type'] = $p['p_mime_type'];
                        $state['files'][$key]['byte_size'] = $p['p_byte_size'];
                        $state['files'][$key]['sha256'] = $sha;
                        $state['files'][$key]['verified_at'] = gmdate(DateTimeInterface::ATOM);
                    }

                    [, $req, $stored, $missing, $pStatus] = $this->computeProgress($state, $colId);
                    if ($pStatus === 'complete') {
                        $now = time();
                        $col['first_completed_at'] ??= gmdate(DateTimeInterface::ATOM, $now);
                        $col['expires_at'] ??= gmdate(DateTimeInterface::ATOM, $now + 168 * 3600);
                        $col['recovery_issue'] = null;
                    }
                    return [
                        'ok' => true,
                        'collection_id' => $colId,
                        'slot' => $slot,
                        'required_files' => $req,
                        'stored_files' => $stored,
                        'missing_slots' => $missing,
                        'progress_status' => $pStatus,
                        'first_completed_at' => $col['first_completed_at'],
                        'expires_at' => $col['expires_at'],
                    ];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_finalize_session') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            $recoverLostQr = !empty($p['p_recover_lost_qr']);
            foreach ($state['sessions'] as $ordCode => &$s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    $colId = $s['collection_id'];
                    $ord = $state['orders'][$ordCode];
                    if ($state['collections'][$colId]['expired_cleaned_at'] !== null
                        || ($state['collections'][$colId]['expires_at'] !== null && strtotime($state['collections'][$colId]['expires_at']) <= time())) {
                        return ['ok' => false, 'error' => 'collection_expired'];
                    }
                    $state['collections'][$colId]['frame_color'] = $p['p_frame_color'];
                    $state['collections'][$colId]['caption'] = substr((string) $p['p_caption'], 0, 48);

                    if (!empty($p['p_queue_print']) && !isset($state['prints'][$sessCode])) {
                        $state['prints'][$sessCode] = [
                            'status' => 'printed', 'simulated' => true,
                            'requested_copies' => $ord['print_copies'],
                            'note' => 'Đã mô phỏng in tự động.',
                        ];
                    }

                    [, $req, $stored, $missing, $pStatus] = $this->computeProgress($state, $colId);
                    if ($pStatus === 'complete' && $state['collections'][$colId]['expires_at'] !== null) {
                        $existingLink = false;
                        $linkCount = 0;
                        $maxIssued = 0;
                        foreach ($state['links'] as $l) {
                            if ($l['collection_id'] === $colId) {
                                $linkCount++;
                                $maxIssued = max($maxIssued, strtotime($l['issued_at']));
                                if ($l['revoked_at'] === null) {
                                    $existingLink = true;
                                }
                            }
                        }
                        $linkIssued = false;
                        $linkRecovered = false;
                        if (!$existingLink && !empty($p['p_download_token_hash'])) {
                            $state['links'][$p['p_download_token_hash']] = [
                                'collection_id' => $colId,
                                'token_hash' => $p['p_download_token_hash'],
                                'issued_at' => gmdate(DateTimeInterface::ATOM),
                                'expires_at' => $state['collections'][$colId]['expires_at'],
                                'revoked_at' => null,
                            ];
                            $linkIssued = true;
                        } elseif ($existingLink && $recoverLostQr && !empty($p['p_download_token_hash'])) {
                            $hasStaffReissue = false;
                            foreach ($state['audit_logs'] ?? [] as $al) {
                                if (($al['collection_id'] ?? '') === $colId && ($al['event'] ?? '') === 'gallery_link_reissued') {
                                    $hasStaffReissue = true;
                                }
                            }
                            $isLatestBoothSession = true;
                            $myIssued = strtotime($s['issued_at']);
                            foreach ($state['sessions'] as $otherSess) {
                                if ($otherSess['booth_id'] === $s['booth_id'] && strtotime($otherSess['issued_at']) > $myIssued) {
                                    $isLatestBoothSession = false;
                                }
                            }
                            if (!$hasStaffReissue && $linkCount <= 2 && $maxIssued >= time() - 600 && $isLatestBoothSession) {
                                $nowIso = gmdate(DateTimeInterface::ATOM);
                                foreach ($state['links'] as &$lnk) {
                                    if ($lnk['collection_id'] === $colId && $lnk['revoked_at'] === null) {
                                        $lnk['revoked_at'] = $nowIso;
                                    }
                                }
                                unset($lnk);
                                $state['links'][$p['p_download_token_hash']] = [
                                    'collection_id' => $colId,
                                    'token_hash' => $p['p_download_token_hash'],
                                    'issued_at' => $nowIso,
                                    'expires_at' => $state['collections'][$colId]['expires_at'],
                                    'revoked_at' => null,
                                ];
                                $linkIssued = true;
                                $linkRecovered = true;
                            }
                        }
                        $state['collections'][$colId]['social'] ??= ($p['p_social_consent'] ?? false) === true;
                        $s['status'] = 'completed';
                        $s['completed_at'] ??= gmdate(DateTimeInterface::ATOM);
                        return [
                            'ok' => true,
                            'complete' => true,
                            'order_code' => $ord['code'],
                            'session_code' => $s['code'],
                            'link_issued' => $linkIssued,
                            'link_already_exists' => $existingLink,
                            'link_recovered' => $linkRecovered,
                            'session_status' => 'completed',
                            'collection_id' => $colId,
                            'required_files' => $req,
                            'stored_files' => $stored,
                            'missing_slots' => [],
                            'expires_at' => $state['collections'][$colId]['expires_at'],
                            'print_job' => $state['prints'][$sessCode] ?? null,
                        ];
                    }
                    $s['status'] = 'syncing';
                    return [
                        'ok' => true,
                        'complete' => false,
                        'order_code' => $ord['code'],
                        'session_code' => $s['code'],
                        'link_issued' => false,
                        'link_already_exists' => false,
                        'link_recovered' => false,
                        'session_status' => 'syncing',
                        'collection_id' => $colId,
                        'required_files' => $req,
                        'stored_files' => $stored,
                        'missing_slots' => $missing,
                        'print_job' => $state['prints'][$sessCode] ?? null,
                    ];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_handoff_recovery') {
            $sessCode = (string) $p['p_session_code'];
            foreach ($state['sessions'] as &$s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    $col = $state['collections'][$s['collection_id']];
                    if ($col['expired_cleaned_at'] !== null || ($col['expires_at'] !== null && strtotime($col['expires_at']) <= time())) {
                        return ['ok' => false, 'error' => 'collection_expired'];
                    }
                    $state['collections'][$s['collection_id']]['recovery_issue'] = $p['p_issue'];
                    $s['status'] = 'completed';
                    return ['ok' => true, 'session_code' => $sessCode];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_mark_media_missing') {
            $colId = (string) $p['p_collection_id'];
            $slot = (string) $p['p_slot'];
            $col = $state['collections'][$colId] ?? null;
            if ($col && ($col['expired_cleaned_at'] !== null || ($col['expires_at'] !== null && strtotime($col['expires_at']) <= time()))) {
                return [];
            }
            $key = $colId . '/' . $slot;
            if (isset($state['files'][$key]) && $state['files'][$key]['state'] === 'stored') {
                $state['files'][$key]['state'] = 'missing';
            }
            return [];
        }

        if ($fn === 'gallery_social_consent') {
            $link = $state['links'][$tokenHash] ?? null;
            if (!$link || $link['revoked_at'] !== null || strtotime($link['expires_at']) <= time()) return ['ok'=>false];
            $col = &$state['collections'][$link['collection_id']];
            if ($p['p_withdraw']) $col['social'] = false;
            return ['ok'=>true,'active'=>$col['social'] ?? false];
        }
        if ($fn === 'gallery_resolve_token') {
            $link = $state['links'][$tokenHash] ?? null;
            if (!$link) {
                return ['state' => 'invalid'];
            }
            $col = $state['collections'][$link['collection_id']];
            $ord = $state['orders'][$col['order_code']];
            $sess = $state['sessions'][$col['order_code']];
            if ($link['revoked_at'] !== null) {
                return ['state' => 'revoked', 'order_code' => $ord['code'], 'session_code' => $sess['code'], 'branch_name' => $ord['branch_name']];
            }
            if (strtotime($link['expires_at']) <= time() || $col['expired_cleaned_at'] !== null) {
                return ['state' => 'expired', 'order_code' => $ord['code'], 'session_code' => $sess['code'], 'branch_name' => $ord['branch_name'], 'expires_at' => $link['expires_at']];
            }
            [$files, $req, $stored, $missing, $pStatus] = $this->computeProgress($state, $col['id']);
            if ($pStatus !== 'complete') {
                return ['state' => 'incomplete', 'collection_id' => $col['id'], 'order_code' => $ord['code'], 'session_code' => $sess['code'], 'branch_name' => $ord['branch_name'], 'booth_name' => $ord['booth_name'], 'stored_files' => $stored, 'required_files' => $req, 'missing_slots' => $missing];
            }
            return [
                'state' => 'ready',
                'collection_id' => $col['id'],
                'order_code' => $ord['code'],
                'session_code' => $sess['code'],
                'branch_name' => $ord['branch_name'],
                'booth_name' => $ord['booth_name'],
                'camera_name' => $ord['filter_name'],
                'frame_name' => $ord['package_name'],
                'frame_color' => $col['frame_color'],
                'caption' => $col['caption'],
                'capture_started_at' => $sess['capture_started_at'],
                'issued_at' => $sess['issued_at'],
                'expires_at' => $link['expires_at'],
                'required_files' => $req,
                'files' => $files,
            ];
        }

        if ($fn === 'cleanup_list_expired_collections') {
            $out = [];
            foreach ($state['collections'] as $col) {
                if ($col['expires_at'] !== null && strtotime($col['expires_at']) <= time() && $col['expired_cleaned_at'] === null) {
                    [$files] = $this->computeProgress($state, $col['id']);
                    $out[] = [
                        'collection_id' => $col['id'],
                        'session_code' => $col['session_code'],
                        'expires_at' => $col['expires_at'],
                        'object_paths' => array_map(static fn($f) => $f['object_path'], $files),
                    ];
                }
            }
            return $out;
        }

        if ($fn === 'cleanup_mark_collection_cleaned') {
            $colId = (string) $p['p_collection_id'];
            if (isset($state['collections'][$colId])) {
                $state['collections'][$colId]['expired_cleaned_at'] = gmdate(DateTimeInterface::ATOM);
            }
            return [];
        }

        throw new RuntimeException('Unexpected fixture RPC: ' . $fn);
    }
}

$origin = 'http://' . ($_SERVER['HTTP_HOST'] ?? '127.0.0.1');
$settings = [
    'PHOTORAIN_MODE' => 'auth',
    'APP_URL' => $origin,
    'VNPAY_TMN_CODE' => 'PHOTORAIN',
    'VNPAY_HASH_SECRET' => 'TESTVNPAYSECRETKEY1234567890',
    'VNPAY_PAY_URL' => 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html',
    'VNPAY_RETURN_URL' => $origin . '/payment-return.php',
    'VNPAY_EXPIRE_MINUTES' => '15',
];

$stateFile = (string) getenv('PHASE4_TEST_STATE');
$storageDir = (string) getenv('PHASE4_STORAGE_DIR');
$service = new Phase4FixtureServiceClient($stateFile);
$storage = new Phase4FixtureStorageClient($storageDir, $origin);
$vnpay = VnpayService::fromSettings($settings);

$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
if (in_array($path, ['/admin', '/staff', '/gallery', '/api/gallery/download', '/api/media/download'], true)) {
    $path .= '.php';
}

if (str_starts_with($path, '/assets/')) {
    $file = dirname(__DIR__) . '/public' . $path;
    if (is_file($file)) {
        $ext = pathinfo($file, PATHINFO_EXTENSION);
        $mime = match ($ext) {
            'css' => 'text/css; charset=utf-8',
            'js' => 'application/javascript; charset=utf-8',
            'jpg', 'jpeg' => 'image/jpeg',
            'png' => 'image/png',
            'svg' => 'image/svg+xml',
            default => 'application/octet-stream',
        };
        header('Content-Type: ' . $mime);
        readfile($file);
        exit;
    }
}

if ($path === '/__mock/storage-object') {
    $objPath = SupabaseStorageClient::validateObjectPath((string) ($_GET['path'] ?? ''));
    $target = $storageDir . '/' . str_replace('/', '_', $objPath);
    if (!is_file($target)) {
        http_response_code(404);
        exit;
    }
    $meta = @json_decode((string) @file_get_contents($target . '.meta.json'), true);
    header('Content-Type: ' . ($meta['mime_type'] ?? 'image/jpeg'));
    readfile($target);
    exit;
}

if ($path === '/__test/delete-object') {
    $objPath = (string) ($_GET['path'] ?? '');
    $storage->deleteObjects([$objPath]);
    echo 'deleted';
    exit;
}

if ($path === '/__test/expire-collection') {
    $colId = (string) ($_GET['id'] ?? '');
    $st = $service->loadState();
    $past = gmdate(DateTimeInterface::ATOM, time() - 3600);
    $st['collections'][$colId]['expires_at'] = $past;
    foreach ($st['links'] as &$lnk) {
        if ($lnk['collection_id'] === $colId) {
            $lnk['expires_at'] = $past;
        }
    }
    $service->saveState($st);
    echo 'expired';
    exit;
}

if ($path === '/__test/clean-collection') {
    $colId = (string) ($_GET['id'] ?? '');
    $st = $service->loadState();
    $past = gmdate(DateTimeInterface::ATOM, time() - 3600);
    $st['collections'][$colId]['expires_at'] = $past;
    $st['collections'][$colId]['expired_cleaned_at'] = gmdate(DateTimeInterface::ATOM);
    $service->saveState($st);
    echo 'cleaned';
    exit;
}

if ($path === '/__test/corrupt-object') {
    $objPath = SupabaseStorageClient::validateObjectPath((string) ($_GET['path'] ?? ''));
    $mode = (string) ($_GET['mode'] ?? 'bytes');
    $target = $storageDir . '/' . str_replace('/', '_', $objPath);
    if (!is_file($target)) {
        http_response_code(404);
        exit;
    }
    $bytes = (string) file_get_contents($target);
    $meta = @json_decode((string) @file_get_contents($target . '.meta.json'), true) ?: [];
    if ($mode === 'bytes' && strlen($bytes) > 0) {
        $bytes[strlen($bytes) - 1] = chr((ord($bytes[strlen($bytes) - 1]) + 1) % 256);
        file_put_contents($target, $bytes);
    } elseif ($mode === 'size') {
        $bytes .= "\x00";
        file_put_contents($target, $bytes);
        $meta['size'] = strlen($bytes);
        file_put_contents($target . '.meta.json', json_encode($meta));
    } elseif ($mode === 'mime') {
        $meta['mime_type'] = 'image/webp';
        file_put_contents($target . '.meta.json', json_encode($meta));
    }
    echo 'corrupted';
    exit;
}

if ($path === '/__test/force-handoff-fail') {
    $st = $service->loadState();
    $st['force_handoff_fail'] = (($_GET['on'] ?? '0') === '1');
    $service->saveState($st);
    echo 'ok';
    exit;
}

if ($path === '/__test/drop-next-finalize') {
    $st = $service->loadState();
    $st['drop_next_finalize'] = (($_GET['on'] ?? '0') === '1');
    $service->saveState($st);
    echo 'ok';
    exit;
}

if ($path === '/' || $path === '/index.php') {
    $kioskSettings = [
        'mode' => 'auth',
        'paired' => false,
        'ready' => false,
        'error' => '',
        'booth_info' => null,
        'active_session' => null,
        'booth' => 'Chưa ghép đôi',
        'branch' => 'PhotoRain',
        'cameras' => [],
        'frames' => [],
        'extra_copy_price' => 20000,
        'vnpay_configured' => true,
    ];
    $rawToken = KioskAuth::readToken();
    if ($rawToken !== null) {
        $cat = $service->rpc('kiosk_get_catalog', ['p_token_hash' => KioskAuth::hashToken($rawToken)]);
        if (!empty($cat['ok'])) {
            $kioskSettings['paired'] = true;
            $kioskSettings['booth_info'] = $cat['booth'];
            $kioskSettings['branch'] = $cat['booth']['branch_name'];
            $kioskSettings['booth'] = $cat['booth']['booth_name'];
            $kioskSettings['ready'] = ($cat['booth']['operational_status'] === 'ready');
            $kioskSettings['cameras'] = $cat['filters'];
            $kioskSettings['frames'] = $cat['packages'];
            if (!empty($cat['booth']['has_active_session'])) {
                $active = $service->rpc('kiosk_get_active_session', ['p_token_hash' => KioskAuth::hashToken($rawToken)]);
                if (!empty($active['has_active_session'])) {
                    $kioskSettings['active_session'] = $active['progress'];
                }
            }
        }
    }
    $branchLabel = $kioskSettings['branch'];
    $boothLabel = $kioskSettings['booth'];
    require dirname(__DIR__) . '/app/views/kiosk.php';
    exit;
}

if ($path === '/gallery.php') {
    GalleryController::show($config, $settings, $service, $storage);
    exit;
}

if ($path === '/api/kiosk/finalize-session.php') {
    $st = $service->loadState();
    if (!empty($st['drop_next_finalize'])) {
        ob_start();
        PhotoSyncController::finalizeSession($settings, $service);
        ob_end_clean();
        $stAfter = $service->loadState();
        $stAfter['drop_next_finalize'] = false;
        $service->saveState($stAfter);
        http_response_code(503);
        header('Content-Type: application/json; charset=utf-8');
        echo json_encode(['ok' => false, 'error' => 'dropped_response', 'message' => 'Mất phản hồi mô phỏng sau khi chốt QR.']);
        exit;
    }
    PhotoSyncController::finalizeSession($settings, $service);
    exit;
}

if ($path === '/api/kiosk/handoff-recovery.php') {
    $st = $service->loadState();
    if (!empty($st['force_handoff_fail'])) {
        http_response_code(503);
        header('Content-Type: application/json; charset=utf-8');
        echo json_encode(['ok' => false, 'error' => 'forced_handoff_failure', 'message' => 'Lỗi máy chủ mô phỏng khi giải phóng máy.']);
        exit;
    }
    PhotoSyncController::handoffRecovery($settings, $service);
    exit;
}

match ($path) {
    '/api/kiosk/pair.php' => KioskApiController::pair($settings, $service),
    '/api/kiosk/catalog.php' => KioskApiController::catalog($settings, $service),
    '/api/kiosk/orders.php' => KioskApiController::createOrder($settings, $service, $vnpay),
    '/api/kiosk/order-status.php' => KioskApiController::orderStatus($settings, $service),
    '/api/kiosk/session-state.php' => KioskApiController::sessionState($settings, $service),
    '/api/kiosk/active-session.php' => PhotoSyncController::activeSession($settings, $service),
    '/api/kiosk/session-progress.php' => PhotoSyncController::sessionProgress($settings, $service),
    '/api/kiosk/upload-photo.php' => PhotoSyncController::uploadPhoto($settings, $service, $storage),
    '/api/gallery/consent.php' => GalleryApiController::socialConsent($service),
    '/api/gallery/download.php' => GalleryApiController::download($settings, $service, $storage),
    '/api/payment/vnpay-ipn.php' => PaymentController::handleIpn($settings, $service, $vnpay),
    '/payment-return.php' => PaymentController::handleReturn($settings, $service, $vnpay, $config),
    default => http_response_code(404),
};
