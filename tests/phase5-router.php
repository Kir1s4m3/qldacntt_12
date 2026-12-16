<?php
declare(strict_types=1);

if (PHP_SAPI !== 'cli-server') {
    http_response_code(404);
    exit;
}

require dirname(__DIR__) . '/app/bootstrap.php';

final class Phase5StateStore
{
    private string $stateFile;
    private string $lockFile;

    public function __construct(string $stateFile)
    {
        $this->stateFile = $stateFile;
        $this->lockFile = $stateFile . '.lock';
        if (!is_file($this->stateFile)) {
            $fp = fopen($this->lockFile, 'c+');
            flock($fp, LOCK_EX);
            try {
                if (!is_file($this->stateFile)) {
                    file_put_contents($this->stateFile, json_encode(self::initialState(), JSON_THROW_ON_ERROR));
                }
            } finally {
                flock($fp, LOCK_UN);
                fclose($fp);
            }
        }
    }

    public function transact(callable $fn): mixed
    {
        $fp = fopen($this->lockFile, 'c+');
        if ($fp === false) {
            throw new RuntimeException('Cannot open state lock.');
        }
        flock($fp, LOCK_EX);
        try {
            $state = json_decode((string) file_get_contents($this->stateFile), true, 512, JSON_THROW_ON_ERROR);
            $result = $fn($state);
            file_put_contents($this->stateFile, json_encode($state, JSON_THROW_ON_ERROR));
            return $result;
        } finally {
            flock($fp, LOCK_UN);
            fclose($fp);
        }
    }

    public static function makeUuid(int $num): string
    {
        return sprintf('00000000-0000-4000-8000-%012d', $num);
    }

    private static function initialState(): array
    {
        $branchA = self::makeUuid(10);
        $branchB = self::makeUuid(11);
        $boothK02 = self::makeUuid(20);
        $itemPaper = self::makeUuid(30);
        $invA = self::makeUuid(31);

        return [
            'seq' => 500,
            'users' => [
                'owner5@example.invalid' => ['id' => self::makeUuid(1), 'locked' => false, 'memberships' => [$branchA => ['role' => 'owner', 'photo_support' => true, 'locked' => false]]],
                'manager5@example.invalid' => ['id' => self::makeUuid(2), 'locked' => false, 'memberships' => [$branchA => ['role' => 'manager', 'photo_support' => true, 'locked' => false]]],
                'staff5@example.invalid' => ['id' => self::makeUuid(3), 'locked' => false, 'memberships' => [$branchA => ['role' => 'staff', 'photo_support' => false, 'locked' => false]]],
                'tech5@example.invalid' => ['id' => self::makeUuid(4), 'locked' => false, 'memberships' => [$branchA => ['role' => 'technician', 'photo_support' => false, 'locked' => false]]],
                'media5@example.invalid' => ['id' => self::makeUuid(5), 'locked' => false, 'memberships' => [$branchA => ['role' => 'media', 'photo_support' => false, 'locked' => false]]],
                'other5@example.invalid' => ['id' => self::makeUuid(6), 'locked' => false, 'memberships' => [$branchB => ['role' => 'owner', 'photo_support' => true, 'locked' => false]]],
            ],
            'branches' => [
                $branchA => ['id' => $branchA, 'code' => 'CG', 'name' => 'Cơ sở 01 · Cầu Giấy', 'address' => '100 Cầu Giấy', 'phone' => '0901234567', 'operating_status' => 'active'],
                $branchB => ['id' => $branchB, 'code' => 'HD', 'name' => 'Cơ sở 02 · Hà Đông', 'address' => '55 Trần Phú', 'phone' => '0907654321', 'operating_status' => 'active'],
            ],
            'booths' => [
                $boothK02 => [
                    'booth_id' => $boothK02,
                    'branch_id' => $branchA,
                    'booth_code' => 'K02',
                    'display_name' => 'Máy chụp K02',
                    'concept' => 'Classic Studio',
                    'description' => '',
                    'operational_status' => 'ready',
                    'paper_remaining' => 100,
                    'ink_remaining_percent' => 85,
                    'min_paper_required' => 8,
                    'min_ink_required' => 5,
                    'paper_per_copy' => 1,
                    'ink_percent_per_copy' => 0,
                    'has_active_token' => true,
                    'token_label' => 'K02',
                ],
            ],
            'kiosk_tokens' => [
                hash('sha256', str_repeat('a', 64)) => $boothK02,
            ],
            'devices' => [
                self::makeUuid(21) => ['id' => self::makeUuid(21), 'branch_id' => $branchA, 'booth_id' => $boothK02, 'booth_name' => 'Máy chụp K02', 'code' => 'CAM-K02', 'name' => 'Canon K02', 'device_type' => 'camera', 'serial_number' => 'SN-CAM-02', 'status' => 'ready', 'technical_note' => ''],
                self::makeUuid(22) => ['id' => self::makeUuid(22), 'branch_id' => $branchA, 'booth_id' => $boothK02, 'booth_name' => 'Máy chụp K02', 'code' => 'PRN-K02', 'name' => 'Printer K02', 'device_type' => 'printer', 'serial_number' => 'SN-PRN-02', 'status' => 'ready', 'technical_note' => ''],
            ],
            'incidents' => [],
            'maintenance_logs' => [],
            'inventory_items' => [
                $itemPaper => [
                    'id' => $itemPaper, 'sku' => 'VT-PAPER-1015', 'name' => 'Giấy in 10x15',
                    'item_type' => 'consumable', 'supply_kind' => 'paper', 'booth_units_per_stock_unit' => 200,
                    'category_name' => 'Giấy', 'unit' => 'cuộn',
                    'specification' => '200 tờ', 'tracking_method' => 'quantity', 'is_active' => true,
                ],
            ],
            'branch_inventories' => [
                $invA => [
                    'id' => $invA, 'branch_id' => $branchA, 'item_id' => $itemPaper,
                    'quantity_on_hand' => 10, 'damaged_quantity' => 0, 'minimum_quantity' => 5,
                ],
            ],
            'stock_movements' => [],
            'accessory_units' => [],
            'orders' => [],
            'attempts' => [],
            'sessions' => [],
            'collections' => [],
            'files' => [],
            'prints' => [],
            'media_folders' => [],
            'media_assets' => [],
            'media_cleanup_jobs' => [],
            'fail_next' => null,
            'staff_shifts' => [
                ['branch_id' => $branchA, 'starts_at' => '2026-12-11T09:00:00Z'],
            ],
        ];
    }
}

final class Phase5FixtureStorageClient extends SupabaseStorageClient
{
    private string $dir;
    private string $origin;
    private string $mockRoute;
    private ?Phase5StateStore $store;

    public function __construct(string $dir, string $origin, string $bucket, string $mockRoute, ?Phase5StateStore $store = null)
    {
        parent::__construct('https://fixture.invalid', 'sb_secret_fixture_only', $bucket);
        $this->dir = $dir;
        $this->origin = rtrim($origin, '/');
        $this->mockRoute = $mockRoute;
        $this->store = $store;
        if (!is_dir($this->dir)) {
            mkdir($this->dir, 0777, true);
        }
    }

    public function uploadObject(string $objectPath, string $binary, string $mimeType, bool $upsert = false): array
    {
        $clean = $this->getBucket() === self::MEDIA_BUCKET
            ? self::validateMediaObjectPath($objectPath)
            : self::validateObjectPath($objectPath);
        $target = $this->dir . '/' . str_replace('/', '_', $clean);

        if (!$upsert) {
            $fp = @fopen($target, 'xb');
            if ($fp === false) {
                throw new RuntimeException('storage_object_exists', 409);
            }
            fwrite($fp, $binary);
            fclose($fp);
        } else {
            file_put_contents($target, $binary);
        }
        file_put_contents($target . '.meta.json', json_encode(['mime_type' => $mimeType, 'size' => strlen($binary)]));
        return ['Key' => $this->getBucket() . '/' . $clean];
    }

    public function verifyObject(string $objectPath): ?array
    {
        $clean = $this->getBucket() === self::MEDIA_BUCKET
            ? self::validateMediaObjectPath($objectPath)
            : self::validateObjectPath($objectPath);
        $target = $this->dir . '/' . str_replace('/', '_', $clean);
        if (!is_file($target)) {
            return null;
        }
        $meta = @json_decode((string) @file_get_contents($target . '.meta.json'), true);
        return is_array($meta) ? $meta : ['size' => filesize($target)];
    }

    public function downloadObject(string $objectPath): ?string
    {
        $clean = $this->getBucket() === self::MEDIA_BUCKET
            ? self::validateMediaObjectPath($objectPath)
            : self::validateObjectPath($objectPath);
        $target = $this->dir . '/' . str_replace('/', '_', $clean);
        if (!is_file($target)) {
            return null;
        }
        $data = @file_get_contents($target);
        return is_string($data) ? $data : null;
    }

    public function createSignedUrl(string $objectPath, int $expiresIn = 300, ?string $downloadName = null): string
    {
        $clean = $this->getBucket() === self::MEDIA_BUCKET
            ? self::validateMediaObjectPath($objectPath)
            : self::validateObjectPath($objectPath);
        $url = $this->origin . $this->mockRoute . '?path=' . rawurlencode($clean);
        if ($downloadName !== null && $downloadName !== '') {
            $url .= '&download=' . rawurlencode($downloadName);
        }
        return $url;
    }

    public function deleteObjects(array $objectPaths): void
    {
        if ($this->store !== null && $this->getBucket() === self::MEDIA_BUCKET) {
            $fail = $this->store->transact(static function (array &$s): ?string {
                $target = $s['fail_next'] ?? null;
                if ($target === 'media_delete' || $target === 'media_rollback_delete') {
                    $s['fail_next'] = null;
                    return $target;
                }
                return null;
            });
            if ($fail !== null) {
                throw new RuntimeException('Simulated Storage delete error: ' . $fail);
            }
        }
        foreach ($objectPaths as $item) {
            $clean = $this->getBucket() === self::MEDIA_BUCKET
                ? self::validateMediaObjectPath((string) $item)
                : self::validateObjectPath((string) $item);
            $target = $this->dir . '/' . str_replace('/', '_', $clean);
            if (is_file($target)) {
                @unlink($target);
            }
            if (is_file($target . '.meta.json')) {
                @unlink($target . '.meta.json');
            }
        }
    }
}

final class Phase5FixtureServiceClient extends SupabaseServiceClient
{
    private Phase5StateStore $store;

    public function __construct(Phase5StateStore $store)
    {
        parent::__construct('https://fixture.invalid', 'sb_secret_fixture_only');
        $this->store = $store;
    }

    protected function request(string $path, array $payload): array
    {
        $fn = basename($path);
        return $this->store->transact(function (array &$state) use ($fn, $payload): array {
            return $this->dispatch($fn, $payload, $state);
        });
    }

    private function dispatch(string $fn, array $p, array &$state): array
    {
        $tokenHash = (string) ($p['p_token_hash'] ?? '');
        $boothId = $state['kiosk_tokens'][$tokenHash] ?? null;
        $booth = $boothId ? ($state['booths'][$boothId] ?? null) : null;

        if ($fn === 'kiosk_resolve_context') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $br = $state['branches'][$booth['branch_id']];
            return ['ok' => true, 'booth_id' => $booth['booth_id'], 'booth_code' => $booth['booth_code'], 'booth_name' => $booth['display_name'], 'operational_status' => $booth['operational_status'], 'branch_id' => $br['id'], 'branch_code' => $br['code'], 'branch_name' => $br['name'], 'has_active_session' => false];
        }

        if ($fn === 'kiosk_create_order') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $br = $state['branches'][$booth['branch_id']];
            if ($br['operating_status'] !== 'active') {
                return ['ok' => false, 'error' => 'branch_unavailable'];
            }
            if ($booth['operational_status'] !== 'ready') {
                return ['ok' => false, 'error' => 'booth_unavailable'];
            }
            if ($booth['paper_remaining'] < max((int) $p['p_print_copies'] * $booth['paper_per_copy'], $booth['min_paper_required'])
                || $booth['ink_remaining_percent'] < $booth['min_ink_required']) {
                return ['ok' => false, 'error' => 'booth_supplies_low'];
            }
            foreach ($state['devices'] as $d) {
                if ($d['booth_id'] === $booth['booth_id'] && in_array($d['device_type'], ['camera', 'printer'], true) && in_array($d['status'], ['faulty', 'maintenance'], true)) {
                    return ['ok' => false, 'error' => 'booth_device_unavailable'];
                }
            }
            $copies = (int) $p['p_print_copies'];
            $amt = 70000 + max(0, $copies - 2) * 20000;
            $ordCode = (string) $p['p_order_code'];
            $ref = (string) $p['p_merchant_ref'];
            $exp = gmdate(DateTimeInterface::ATOM, time() + 900);
            $ordId = Phase5StateStore::makeUuid(++$state['seq']);
            $state['orders'][$ordCode] = [
                'id' => $ordId, 'code' => $ordCode, 'branch_id' => $booth['branch_id'], 'booth_id' => $booth['booth_id'],
                'amount_vnd' => $amt, 'print_copies' => $copies, 'status' => 'pending_payment',
                'package_name_snapshot' => 'Dải ảnh', 'filter_name_snapshot' => 'Classic',
                'capture_count' => 4, 'deliver_shots' => true, 'created_at' => gmdate(DateTimeInterface::ATOM), 'paid_at' => null,
            ];
            $state['attempts'][$ref] = ['order_id' => $ordId, 'order_code' => $ordCode, 'merchant_reference' => $ref, 'amount_vnd' => $amt, 'status' => 'pending', 'expires_at' => $exp];
            return ['ok' => true, 'order_code' => $ordCode, 'merchant_reference' => $ref, 'amount_vnd' => $amt, 'print_copies' => $copies, 'expires_at' => $exp, 'booth_code' => $booth['booth_code']];
        }

        if ($fn === 'process_vnpay_ipn') {
            $ref = (string) $p['p_merchant_ref'];
            if (!isset($state['attempts'][$ref])) {
                return ['rsp_code' => '01'];
            }
            $att = &$state['attempts'][$ref];
            $ord = &$state['orders'][$att['order_code']];
            $att['status'] = 'paid';
            $ord['status'] = 'paid';
            $ord['paid_at'] = gmdate(DateTimeInterface::ATOM);
            $sessCode = 'SS-P5-' . (++$state['seq']);
            $sessId = Phase5StateStore::makeUuid(++$state['seq']);
            $colId = Phase5StateStore::makeUuid(++$state['seq']);
            $state['sessions'][$ord['code']] = ['id' => $sessId, 'code' => $sessCode, 'order_id' => $ord['id'], 'order_code' => $ord['code'], 'branch_id' => $ord['branch_id'], 'booth_id' => $ord['booth_id'], 'status' => 'granted', 'collection_id' => $colId, 'issued_at' => gmdate(DateTimeInterface::ATOM)];
            $state['collections'][$colId] = ['id' => $colId, 'session_code' => $sessCode, 'expires_at' => null, 'expired_cleaned_at' => null];
            for ($i = 0; $i <= 4; $i++) {
                $slot = $i === 0 ? 'final' : 'shot_' . $i;
                $state['files'][$colId . '/' . $slot] = ['collection_id' => $colId, 'position' => $i, 'slot' => $slot, 'state' => 'pending', 'object_path' => $colId . '/' . $i, 'mime_type' => null, 'byte_size' => null, 'sha256' => null, 'pending_sha256' => null, 'pending_claimed_at' => null];
            }
            return ['rsp_code' => '00', 'message' => 'Confirm Success', 'session_code' => $sessCode];
        }

        if ($fn === 'kiosk_get_order_status') {
            $ord = $state['orders'][(string) $p['p_order_code']] ?? null;
            if (!$ord) {
                return ['ok' => false, 'error' => 'order_not_found'];
            }
            return ['ok' => true, 'order_status' => $ord['status'], 'session' => $state['sessions'][$ord['code']] ?? null];
        }

        if ($fn === 'kiosk_prepare_upload_slot') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            $slot = (string) $p['p_slot'];
            $sha = (string) ($p['p_sha256'] ?? '');
            foreach ($state['sessions'] as $s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    $key = $s['collection_id'] . '/' . $slot;
                    $f = &$state['files'][$key];
                    if ($f['state'] === 'stored' && $f['sha256'] !== $sha) {
                        return ['ok' => false, 'error' => 'slot_already_stored'];
                    }
                    if ($f['state'] === 'pending' && $f['pending_sha256'] !== null && $f['pending_sha256'] !== $sha) {
                        return ['ok' => false, 'error' => 'slot_upload_conflict'];
                    }
                    if ($f['state'] === 'pending' && $sha !== '') {
                        $f['pending_sha256'] = $sha;
                        $f['pending_claimed_at'] = time();
                    }
                    return ['ok' => true, 'collection_id' => $s['collection_id'], 'slot' => $slot, 'object_path' => $f['object_path'], 'current_state' => $f['state'], 'current_sha256' => $f['sha256']];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'kiosk_confirm_media_upload') {
            $sessCode = (string) $p['p_session_code'];
            $slot = (string) $p['p_slot'];
            $sha = (string) $p['p_sha256'];
            foreach ($state['sessions'] as $s) {
                if ($s['code'] === $sessCode && $s['booth_id'] === $booth['booth_id']) {
                    $key = $s['collection_id'] . '/' . $slot;
                    $f = &$state['files'][$key];
                    if ($f['state'] === 'pending' && $f['pending_sha256'] !== null && $f['pending_sha256'] !== $sha) {
                        return ['ok' => false, 'error' => 'slot_upload_conflict'];
                    }
                    $f['state'] = 'stored';
                    $f['mime_type'] = $p['p_mime_type'];
                    $f['byte_size'] = $p['p_byte_size'];
                    $f['sha256'] = $sha;
                    $f['pending_sha256'] = null;
                    return ['ok' => true, 'slot' => $slot];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        return ['ok' => true];
    }
}

final class Phase5FixtureClient extends SupabaseClient
{
    private Phase5StateStore $store;

    public function __construct(Phase5StateStore $store)
    {
        parent::__construct('https://fixture.invalid', 'sb_publishable_fixture');
        $this->store = $store;
    }

    protected function request(string $path, ?string $userToken, ?array $payload = null): array
    {
        if (str_starts_with($path, '/auth/v1/token?grant_type=password')) {
            $email = strtolower(trim((string) ($payload['email'] ?? '')));
            $state = $this->store->transact(static fn(array $s) => $s);
            if (!isset($state['users'][$email])) {
                throw new RuntimeException('Invalid login', 401);
            }
            $jwt = 'hdr.' . rtrim(strtr(base64_encode(json_encode(['sub' => $state['users'][$email]['id'], 'email' => $email])), '+/', '-_'), '=') . '.sig';
            return ['access_token' => $jwt, 'refresh_token' => 'ref_' . $email, 'expires_in' => 3600];
        }
        if (str_starts_with($path, '/auth/v1/logout')) {
            return [];
        }

        $email = '';
        if ($userToken) {
            $parts = explode('.', $userToken);
            $claims = json_decode((string) base64_decode(strtr($parts[1] ?? '', '-_', '+/')), true);
            $email = (string) ($claims['email'] ?? '');
        }

        if (str_starts_with($path, '/rest/v1/rpc/')) {
            $fn = strtok(substr($path, strlen('/rest/v1/rpc/')), '?');
            return $this->store->transact(fn(array &$s) => $this->handleRpc($fn, $email, $payload ?? [], $s));
        }

        $table = strtok(substr($path, strlen('/rest/v1/')), '?');
        return $this->store->transact(fn(array $s) => $this->handleSelect($table, $email, $s));
    }

    private function requireRole(array $state, string $email, string $site, array $allowed): string
    {
        $u = $state['users'][$email] ?? null;
        if (!$u || !empty($u['locked'])) {
            throw new RuntimeException('Access denied (HTTP 403).', 403);
        }
        $m = $u['memberships'][$site] ?? null;
        if (!$m || !empty($m['locked']) || !in_array($m['role'], $allowed, true)) {
            throw new RuntimeException('Access denied (HTTP 403).', 403);
        }
        return $m['role'];
    }

    private function handleSelect(string $table, string $email, array $state): array
    {
        $u = $state['users'][$email] ?? null;
        if (!$u || !empty($u['locked'])) {
            throw new RuntimeException('Access denied (HTTP 403).', 403);
        }
        if ($table === 'branches') {
            $out = [];
            foreach ($u['memberships'] as $bid => $m) {
                if (empty($m['locked']) && isset($state['branches'][$bid])) {
                    $out[] = $state['branches'][$bid];
                }
            }
            return $out;
        }
        if ($table === 'branch_memberships') {
            $out = [];
            foreach ($u['memberships'] as $bid => $m) {
                if (empty($m['locked'])) {
                    $out[] = ['branch_id' => $bid, 'role' => $m['role'], 'photo_support' => !empty($m['photo_support'])];
                }
            }
            return $out;
        }
        if ($table === 'staff_shifts') {
            return $state['staff_shifts'];
        }
        if ($table === 'service_orders') {
            return array_values($state['orders']);
        }
        if ($table === 'payment_attempts') {
            return array_values($state['attempts']);
        }
        if ($table === 'photo_sessions') {
            return array_values($state['sessions']);
        }
        return [];
    }

    private function handleRpc(string $fn, string $email, array $p, array &$state): array
    {
        $u = $state['users'][$email] ?? null;
        if (!$u || !empty($u['locked'])) {
            throw new RuntimeException('Access denied (HTTP 403).', 403);
        }

        $site = (string) ($p['site'] ?? '');
        if (in_array($fn,['list_media_photos','set_media_photos','get_social_photo'],true)) {
            $this->requireRole($state,$email,$site,['owner','manager','media']);
            $ids=['00000000-0000-4000-8000-000000000077','00000000-0000-4000-8000-000000000078'];
            if ($fn==='list_media_photos') {
                return array_map(fn($id)=>['id'=>$id,'agreed_at'=>'2026-12-01T08:00Z','expires_at'=>'2026-12-08T08:00Z',
                    'placements'=>array_values($state['social_pick'][$site][$id] ?? [])],$ids);
            }
            if ($fn==='set_media_photos') {
                $folder=$p['p_folder_id'] ?? '';
                foreach ($p['p_ids'] as $id) {
                    if ($p['p_add']) $state['social_pick'][$site][$id][$folder]=['folder'=>$folder,'added_at'=>'2026-12-01T09:00Z'];
                    else unset($state['social_pick'][$site][$id][$folder]);
                }
                return [];
            }
            $id=$p['p_id'];
            if (!in_array($id,$ids,true)) return [];
            $bytes=file_get_contents(getenv('PHASE5_PHOTO_DIR').'/'.$id.'_0');
            return ['object_path'=>$id.'/0','mime_type'=>'image/png','sha256'=>hash('sha256',$bytes)];
        }
        if ($fn === 'list_managed_branches') {
            $out = [];
            foreach ($u['memberships'] as $bid => $m) {
                if (empty($m['locked']) && isset($state['branches'][$bid])) {
                    $out[] = $state['branches'][$bid] + ['role' => $m['role']];
                }
            }
            return $out;
        }


        if ($fn === 'upsert_branch') {
            $bid = $p['p_branch_id'] ?? null;
            if ($bid) {
                $this->requireRole($state, $email, (string) $bid, ['owner']);
                $state['branches'][$bid]['name'] = $p['p_name'];
                $state['branches'][$bid]['address'] = $p['p_address'];
                $state['branches'][$bid]['phone'] = $p['p_phone'];
                $state['branches'][$bid]['operating_status'] = $p['p_status'];
                return ['ok' => true, 'branch_id' => $bid];
            }
            $newId = Phase5StateStore::makeUuid(++$state['seq']);
            $state['branches'][$newId] = ['id' => $newId, 'code' => $p['p_code'], 'name' => $p['p_name'], 'address' => $p['p_address'] ?? '', 'phone' => $p['p_phone'] ?? '', 'operating_status' => $p['p_status'] ?? 'active'];
            $state['users'][$email]['memberships'][$newId] = ['role' => 'owner', 'photo_support' => true, 'locked' => false];
            return ['ok' => true, 'branch_id' => $newId];
        }

        if ($fn === 'account_change_history') {
            $this->requireRole($state, $email, $site, ['owner']);
            return [
                ['recorded_at'=>'2026-11-01T00:00:00Z','actor'=>$email,'employee'=>'staff5@example.invalid',
                 'action'=>'employee_lock','current_value'=>true],
                ['recorded_at'=>'2026-10-31T00:00:00Z','actor'=>$email,'employee'=>'staff5@example.invalid',
                 'action'=>'photo_support','current_value'=>false],
            ];
        }
        if ($fn === 'branch_accounts_with_support') {
            $this->requireRole($state, $email, $site, ['owner']);
            $out = [];
            foreach ($state['users'] as $em => $usr) {
                if (isset($usr['memberships'][$site])) {
                    $m = $usr['memberships'][$site];
                    $out[] = ['email' => $em, 'role' => $m['role'], 'locked' => !empty($usr['locked']) || !empty($m['locked']), 'photo_support' => !empty($m['photo_support'])];
                }
            }
            return $out;
        }

        if ($fn === 'branch_kiosks' || $fn === 'list_branch_operations_booths') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            $out = [];
            foreach ($state['booths'] as $b) {
                if ($b['branch_id'] === $site) {
                    if (!empty($p['p_status']) && $b['operational_status'] !== $p['p_status']) {
                        continue;
                    }
                    $b['open_incidents'] = count(array_filter($state['incidents'], static fn($i) => $i['booth_id'] === $b['booth_id'] && $i['status'] !== 'resolved'));
                    $out[] = $b;
                }
            }
            return $out;
        }

        if ($fn === 'upsert_booth') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            $id = Phase5StateStore::makeUuid(++$state['seq']);
            $state['booths'][$id] = [
                'booth_id' => $id, 'branch_id' => $site, 'booth_code' => strtoupper($p['p_code']),
                'display_name' => $p['p_display_name'], 'concept' => $p['p_concept'] ?? '', 'description' => '',
                'operational_status' => 'ready', 'paper_remaining' => 100, 'ink_remaining_percent' => 100,
                'min_paper_required' => (int) ($p['p_min_paper'] ?? 8), 'min_ink_required' => (int) ($p['p_min_ink'] ?? 5),
                'paper_per_copy' => 1, 'ink_percent_per_copy' => 0, 'has_active_token' => false, 'token_label' => '',
            ];
            return ['ok' => true, 'booth_id' => $id];
        }

        if ($fn === 'list_branch_devices') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            return array_values(array_filter($state['devices'], static fn($d) => $d['branch_id'] === $site));
        }

        if ($fn === 'upsert_booth_device') {
            $role = $this->requireRole($state, $email, $site, ['owner', 'manager', 'technician']);
            $did = $p['p_device_id'] ?? null;
            if (!$did) {
                if (!in_array($role, ['owner', 'manager'], true)) {
                    throw new RuntimeException('Access denied (HTTP 403).', 403);
                }
                $did = Phase5StateStore::makeUuid(++$state['seq']);
                $bid = $p['p_booth_id'] ?? null;
                $state['devices'][$did] = [
                    'id' => $did, 'branch_id' => $site, 'booth_id' => $bid,
                    'booth_name' => $bid && isset($state['booths'][$bid]) ? $state['booths'][$bid]['display_name'] : 'Kho',
                    'code' => strtoupper($p['p_code']), 'name' => $p['p_name'], 'device_type' => $p['p_device_type'],
                    'serial_number' => $p['p_serial'] ?? '', 'status' => $p['p_status'], 'technical_note' => $p['p_note'] ?? '',
                ];
            } else {
                $state['devices'][$did]['status'] = $p['p_status'];
                $state['devices'][$did]['technical_note'] = $p['p_note'] ?? '';
            }
            return ['ok' => true, 'device_id' => $did];
        }

        if ($fn === 'record_booth_inspection') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'technician']);
            $bid = (string) $p['p_booth_id'];
            $state['booths'][$bid]['operational_status'] = $p['p_next_status'];
            $state['booths'][$bid]['paper_remaining'] = (int) $p['p_paper'];
            $state['booths'][$bid]['ink_remaining_percent'] = (int) $p['p_ink'];
            $state['maintenance_logs'][] = ['recorded_at' => gmdate(DateTimeInterface::ATOM), 'booth_name' => $state['booths'][$bid]['display_name'], 'device_name' => null, 'action_type' => 'inspection', 'actor_email' => $email, 'note' => $p['p_note']];
            return ['ok' => true];
        }

        if ($fn === 'list_maintenance_logs') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            return array_reverse($state['maintenance_logs']);
        }

        if ($fn === 'list_booth_incidents') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            return array_values(array_filter($state['incidents'], static fn($i) => $i['branch_id'] === $site));
        }

        if ($fn === 'open_booth_incident') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            $bid = (string) $p['p_booth_id'];
            $sum = trim((string) $p['p_summary']);
            if ($sum === '') {
                throw new RuntimeException('Summary required', 400);
            }
            $dedupe = ($p['p_device_id'] ?: 'booth') . ':' . strtolower($sum);
            foreach ($state['incidents'] as $ex) {
                if ($ex['booth_id'] === $bid && $ex['dedupe_key'] === $dedupe && $ex['status'] !== 'resolved') {
                    throw new RuntimeException('Duplicate active incident', 409);
                }
            }
            $id = Phase5StateStore::makeUuid(++$state['seq']);
            $state['incidents'][$id] = [
                'id' => $id, 'branch_id' => $site, 'booth_id' => $bid, 'booth_name' => $state['booths'][$bid]['display_name'],
                'device_name' => null, 'order_code' => $p['p_order_code'] ?: null, 'status' => 'open', 'severity' => $p['p_severity'],
                'summary' => $sum, 'resolution_note' => '', 'dedupe_key' => $dedupe,
                'opened_by_email' => $email, 'assigned_to_email' => null, 'resolved_by_email' => null,
            ];
            if (!empty($p['p_pause_booth']) || in_array($p['p_severity'], ['high', 'critical'], true)) {
                $state['booths'][$bid]['operational_status'] = 'maintenance';
            }
            return ['ok' => true, 'incident_id' => $id];
        }

        if ($fn === 'claim_booth_incident') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'technician']);
            $iid = (string) $p['p_incident_id'];
            if (!isset($state['incidents'][$iid]) || $state['incidents'][$iid]['status'] !== 'open') {
                throw new RuntimeException('Incident is not open', 400);
            }
            $state['incidents'][$iid]['status'] = 'in_progress';
            $state['incidents'][$iid]['assigned_to_email'] = $email;
            return ['ok' => true, 'status' => 'in_progress'];
        }

        if ($fn === 'resolve_booth_incident') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'technician']);
            $iid = (string) $p['p_incident_id'];
            $note = trim((string) ($p['p_resolution_note'] ?? ''));
            if ($note === '') {
                throw new RuntimeException('Resolution note is required', 400);
            }
            if (!isset($state['incidents'][$iid]) || !in_array($state['incidents'][$iid]['status'], ['in_progress', 'escalated'], true)) {
                throw new RuntimeException('Incident must be claimed', 400);
            }
            $bid = $state['incidents'][$iid]['booth_id'];
            if (!empty($p['p_return_booth_ready']) && ($p['p_paper'] ?? $state['booths'][$bid]['paper_remaining']) < $state['booths'][$bid]['min_paper_required']) {
                throw new RuntimeException('Booth does not meet ready conditions', 400);
            }
            $state['incidents'][$iid]['status'] = 'resolved';
            $state['incidents'][$iid]['resolution_note'] = $note;
            $state['incidents'][$iid]['resolved_by_email'] = $email;
            if (!empty($p['p_return_booth_ready'])) {
                $state['booths'][$bid]['operational_status'] = 'ready';
            }
            return ['ok' => true, 'status' => 'resolved'];
        }

        if ($fn === 'list_branch_inventory') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            $items = [];
            foreach ($state['branch_inventories'] as $bi) {
                if ($bi['branch_id'] !== $site) {
                    continue;
                }
                $ii = $state['inventory_items'][$bi['item_id']];
                $isLow = $bi['quantity_on_hand'] <= $bi['minimum_quantity'];
                if (!empty($p['p_low_only']) && !$isLow) {
                    continue;
                }
                $items[] = $ii + ['item_id' => $ii['id'], 'branch_inventory_id' => $bi['id'], 'quantity_on_hand' => $bi['quantity_on_hand'], 'damaged_quantity' => $bi['damaged_quantity'], 'minimum_quantity' => $bi['minimum_quantity'], 'is_low' => $isLow];
            }
            return ['items' => $items, 'movements' => array_reverse($state['stock_movements']), 'accessory_units' => array_values($state['accessory_units'])];
        }

        if ($fn === 'upsert_inventory_item') {
            $this->requireRole($state, $email, $site, ['owner']);
            $itemId = Phase5StateStore::makeUuid(++$state['seq']);
            $invId = Phase5StateStore::makeUuid(++$state['seq']);
            $supplyKind = $p['p_supply_kind'] ?? ($p['p_item_type'] === 'accessory' ? 'accessory' : 'paper');
            $conv = $p['p_booth_units_per_stock_unit'] ?? null;
            $state['inventory_items'][$itemId] = [
                'id' => $itemId, 'sku' => strtoupper($p['p_sku']), 'name' => $p['p_name'],
                'item_type' => $p['p_item_type'], 'supply_kind' => $supplyKind, 'booth_units_per_stock_unit' => $conv,
                'category_name' => $p['p_category'] ?? '',
                'unit' => $p['p_unit'], 'specification' => $p['p_spec'] ?? '', 'tracking_method' => $p['p_tracking_method'] ?? 'quantity', 'is_active' => true,
            ];
            $state['branch_inventories'][$invId] = [
                'id' => $invId, 'branch_id' => $site, 'item_id' => $itemId,
                'quantity_on_hand' => (int) ($p['p_opening_qty'] ?? 0), 'damaged_quantity' => 0, 'minimum_quantity' => (int) ($p['p_minimum_qty'] ?? 10),
            ];
            return ['ok' => true, 'item_id' => $itemId];
        }

        if ($fn === 'list_global_inventory_catalog') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            return array_values($state['inventory_items']);
        }

        if ($fn === 'upsert_branch_inventory_config') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            $itemId = (string) $p['p_item_id'];
            foreach ($state['branch_inventories'] as &$bi) {
                if ($bi['branch_id'] === $site && $bi['item_id'] === $itemId) {
                    $bi['minimum_quantity'] = (int) $p['p_minimum_qty'];
                    return ['ok' => true, 'branch_inventory_id' => $bi['id'], 'minimum_quantity' => $bi['minimum_quantity'], 'created' => false];
                }
            }
            $invId = Phase5StateStore::makeUuid(++$state['seq']);
            $state['branch_inventories'][$invId] = ['id' => $invId, 'branch_id' => $site, 'item_id' => $itemId, 'quantity_on_hand' => (int) ($p['p_opening_qty'] ?? 0), 'damaged_quantity' => 0, 'minimum_quantity' => (int) $p['p_minimum_qty']];
            return ['ok' => true, 'branch_inventory_id' => $invId, 'minimum_quantity' => (int) $p['p_minimum_qty'], 'created' => true];
        }

        if ($fn === 'record_stock_movement') {
            $role = $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff']);
            if ($role === 'staff' && !in_array($p['p_reason'], ['usage', 'damaged'], true)) {
                throw new RuntimeException('Access denied (HTTP 403).', 403);
            }
            $delta = (int) ($p['p_delta'] ?? 0);
            $dmgDelta = (int) ($p['p_damaged_delta'] ?? 0);
            if ($p['p_reason'] === 'receipt' && ($delta <= 0 || $dmgDelta !== 0)) {
                throw new RuntimeException('Receipt must increase stock', 400);
            }
            if ($p['p_reason'] === 'usage' && ($delta >= 0 || $dmgDelta !== 0)) {
                throw new RuntimeException('Usage must decrease stock', 400);
            }
            if ($p['p_reason'] === 'damaged' && ($dmgDelta <= 0 || $delta !== -$dmgDelta)) {
                throw new RuntimeException('Damaged record must convert usable stock 1-for-1', 400);
            }
            $key = $p['p_idempotency_key'] ?? null;
            $fp = $key ? ('move|' . $site . '|' . $p['p_item_id'] . '|' . $p['p_reason'] . '|' . $delta . '|' . $dmgDelta) : null;
            if ($key !== null && $key !== '') {
                foreach ($state['stock_movements'] as $ex) {
                    if (($ex['branch_id'] ?? '') === $site && ($ex['idempotency_key'] ?? '') === $key) {
                        if (($ex['request_fingerprint'] ?? '') !== $fp) {
                            throw new RuntimeException('idempotency_key_conflict', 409);
                        }
                        return ['ok' => true, 'idempotent' => true, 'quantity_after' => $ex['quantity_after']];
                    }
                }
            }
            foreach ($state['branch_inventories'] as &$bi) {
                if ($bi['branch_id'] === $site && $bi['item_id'] === $p['p_item_id']) {
                    $newQty = $bi['quantity_on_hand'] + $delta;
                    if ($newQty < 0 || ($bi['damaged_quantity'] + $dmgDelta) < 0) {
                        throw new RuntimeException('insufficient_stock', 400);
                    }
                    $before = $bi['quantity_on_hand'];
                    $bi['quantity_on_hand'] = $newQty;
                    $bi['damaged_quantity'] += $dmgDelta;
                    $state['stock_movements'][] = ['branch_id' => $site, 'item_name' => $state['inventory_items'][$p['p_item_id']]['name'], 'reason' => $p['p_reason'], 'delta' => $delta, 'quantity_after' => $newQty, 'note' => $p['p_note'] ?? '', 'idempotency_key' => $key, 'request_fingerprint' => $fp, 'actor_email' => $email, 'recorded_at' => gmdate(DateTimeInterface::ATOM)];
                    return ['ok' => true, 'idempotent' => false, 'quantity_before' => $before, 'quantity_after' => $newQty, 'is_low' => ($newQty <= $bi['minimum_quantity'])];
                }
            }
            throw new RuntimeException('Item not found', 404);
        }

        if ($fn === 'load_booth_supplies') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'technician']);
            $qty = (int) $p['p_quantity'];
            $units = (int) $p['p_units_added'];
            $item = $state['inventory_items'][$p['p_item_id']] ?? null;
            if (!$item || ($item['supply_kind'] ?? 'other') !== $p['p_target_kind']) {
                throw new RuntimeException('Item supply kind does not match target booth supply', 400);
            }
            if (!empty($item['booth_units_per_stock_unit']) && $units !== $qty * (int) $item['booth_units_per_stock_unit']) {
                throw new RuntimeException('Invalid supply conversion ratio', 400);
            }
            $key = $p['p_idempotency_key'] ?? null;
            $fp = $key ? ('load|' . $site . '|' . $p['p_booth_id'] . '|' . $p['p_item_id'] . '|' . $qty . '|' . $p['p_target_kind'] . '|' . $units) : null;
            if ($key !== null && $key !== '') {
                foreach ($state['stock_movements'] as $ex) {
                    if (($ex['branch_id'] ?? '') === $site && ($ex['idempotency_key'] ?? '') === $key) {
                        if (($ex['request_fingerprint'] ?? '') !== $fp) {
                            throw new RuntimeException('idempotency_key_conflict', 409);
                        }
                        return ['ok' => true, 'idempotent' => true, 'warehouse_quantity_after' => $ex['quantity_after']];
                    }
                }
            }
            foreach ($state['branch_inventories'] as &$bi) {
                if ($bi['branch_id'] === $site && $bi['item_id'] === $p['p_item_id']) {
                    if ($bi['quantity_on_hand'] < $qty) {
                        throw new RuntimeException('insufficient_stock', 400);
                    }
                    $bi['quantity_on_hand'] -= $qty;
                    $bid = (string) $p['p_booth_id'];
                    if ($p['p_target_kind'] === 'paper') {
                        $state['booths'][$bid]['paper_remaining'] += $units;
                    } else {
                        $state['booths'][$bid]['ink_remaining_percent'] = min(100, $state['booths'][$bid]['ink_remaining_percent'] + $units);
                    }
                    $state['stock_movements'][] = ['branch_id' => $site, 'item_name' => $item['name'], 'reason' => 'booth_load', 'delta' => -$qty, 'quantity_after' => $bi['quantity_on_hand'], 'note' => $p['p_note'] ?? '', 'idempotency_key' => $key, 'request_fingerprint' => $fp, 'actor_email' => $email, 'recorded_at' => gmdate(DateTimeInterface::ATOM)];
                    return ['ok' => true, 'idempotent' => false, 'warehouse_quantity_after' => $bi['quantity_on_hand']];
                }
            }
            throw new RuntimeException('Item not found', 404);
        }

        if ($fn === 'report_print_issue') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            foreach ($state['prints'] as &$job) {
                if ($job['id'] !== $p['p_print_job_id']) continue;
                $job['status'] = $p['p_printed_copies'] ? 'partial' : 'failed';
                $job['printed_copies'] = $p['p_printed_copies'];
                $job['wasted_copies'] = $p['p_wasted_copies'];
                $job['error_description'] = $p['p_error_description'];
                $job['confirmed_by_email'] = $email;
                return ['ok' => true];
            }
            throw new RuntimeException('Print job not found');
        }
        if ($fn === 'request_reprint') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            if (!preg_match('/^[a-f0-9]{32}$/', $p['p_request_key'])) throw new RuntimeException('invalid_reprint');
            foreach ($state['prints'] as $original) {
                if ($original['session_id'] !== $p['p_session_id']) continue;
                $state['prints'][] = [
                    'id' => 'reprint-' . $p['p_request_key'], 'kind' => 'reprint',
                    'status' => 'printed', 'simulated' => true, 'note' => $p['p_note'],
                    'requested_copies' => $p['p_copies'], 'printed_copies' => $p['p_copies'],
                    'wasted_copies' => 0, 'error_description' => '',
                ] + $original;
                return ['ok' => true, 'status' => 'printed', 'printed_copies' => $p['p_copies']];
            }
            throw new RuntimeException('Session not found');
        }
        if ($fn === 'list_branch_print_jobs') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff', 'technician']);
            return array_values($state['prints']);
        }

        if ($fn === 'list_media_library') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            return [
                'folders' => array_values(array_filter($state['media_folders'], static fn($f) => $f['branch_id'] === $site)),
                'assets' => array_values(array_filter($state['media_assets'], static fn($a) => $a['branch_id'] === $site && ($p['p_status'] === 'all' || $a['status'] === $p['p_status']))),
            ];
        }

        if ($fn === 'upsert_media_folder') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            $id = Phase5StateStore::makeUuid(++$state['seq']);
            $state['media_folders'][$id] = ['id' => $id, 'branch_id' => $site, 'parent_folder_id' => $p['p_parent_id'] ?? null, 'name' => $p['p_name'], 'description' => $p['p_description'] ?? '', 'created_at' => gmdate(DateTimeInterface::ATOM)];
            return ['ok' => true, 'folder_id' => $id];
        }

        if ($fn === 'prepare_media_asset_upload') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            if (trim((string) ($p['p_name'] ?? '')) === '') {
                throw new RuntimeException('Invalid media asset payload', 400);
            }
            return ['ok' => true, 'object_path' => $p['p_object_path']];
        }

        if ($fn === 'create_media_asset') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            if (($state['fail_next'] ?? null) === 'create_media_asset') {
                $state['fail_next'] = null;
                throw new RuntimeException('Simulated PostgreSQL insert failure', 500);
            }
            if (($state['fail_next'] ?? null) === 'create_media_asset_and_rollback') {
                $state['fail_next'] = 'media_rollback_delete';
                throw new RuntimeException('Simulated PostgreSQL insert failure with rollback failure', 500);
            }
            $id = Phase5StateStore::makeUuid(++$state['seq']);
            $fid = $p['p_folder_id'] ?? null;
            $state['media_assets'][$id] = [
                'id' => $id, 'branch_id' => $site, 'folder_id' => $fid,
                'folder_name' => $fid && isset($state['media_folders'][$fid]) ? $state['media_folders'][$fid]['name'] : null,
                'material_code' => null, 'name' => $p['p_name'], 'asset_kind' => $p['p_asset_kind'],
                'description' => $p['p_description'] ?? '', 'file_name' => $p['p_file_name'], 'mime_type' => $p['p_mime_type'],
                'byte_size' => $p['p_byte_size'], 'sha256' => $p['p_sha256'], 'object_path' => $p['p_object_path'],
                'bucket' => 'media-library', 'status' => 'active', 'created_by_email' => $email, 'updated_at' => gmdate(DateTimeInterface::ATOM),
            ];
            return ['ok' => true, 'asset_id' => $id];
        }

        if ($fn === 'update_media_asset') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            $aid = (string) $p['p_asset_id'];
            $state['media_assets'][$aid]['name'] = $p['p_name'];
            $state['media_assets'][$aid]['status'] = $p['p_status'];
            return ['ok' => true];
        }

        if ($fn === 'begin_delete_media_asset') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            $aid = (string) $p['p_asset_id'];
            if (!isset($state['media_assets'][$aid]) || $state['media_assets'][$aid]['branch_id'] !== $site) {
                throw new RuntimeException('Media asset not found', 404);
            }
            $state['media_assets'][$aid]['status'] = 'deleting';
            return ['ok' => true, 'asset_id' => $aid, 'bucket' => 'media-library', 'object_path' => $state['media_assets'][$aid]['object_path']];
        }

        if ($fn === 'finalize_delete_media_asset') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            $aid = (string) $p['p_asset_id'];
            $obj = $state['media_assets'][$aid]['object_path'] ?? '';
            unset($state['media_assets'][$aid]);
            foreach ($state['media_cleanup_jobs'] as &$cj) {
                if ($cj['object_path'] === $obj) {
                    $cj['status'] = 'resolved';
                }
            }
            return ['ok' => true, 'asset_id' => $aid, 'object_path' => $obj];
        }

        if ($fn === 'record_media_cleanup_failure') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            $jid = Phase5StateStore::makeUuid(++$state['seq']);
            $state['media_cleanup_jobs'][] = [
                'id' => $jid, 'branch_id' => $site, 'asset_id' => $p['p_asset_id'] ?? null,
                'object_path' => $p['p_object_path'], 'reason' => $p['p_reason'],
                'last_error' => $p['p_error'] ?? '', 'status' => 'pending', 'retry_count' => 1,
                'updated_at' => gmdate(DateTimeInterface::ATOM),
            ];
            return ['ok' => true, 'cleanup_job_id' => $jid, 'status' => 'pending'];
        }

        if ($fn === 'list_media_cleanup_jobs') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            return array_values(array_filter($state['media_cleanup_jobs'], static fn($j) => $j['branch_id'] === $site && $j['status'] === 'pending'));
        }

        if ($fn === 'delete_media_asset') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            $aid = (string) $p['p_asset_id'];
            $obj = $state['media_assets'][$aid]['object_path'] ?? '';
            unset($state['media_assets'][$aid]);
            return ['ok' => true, 'object_path' => $obj];
        }

        if ($fn === 'get_media_asset_download') {
            $this->requireRole($state, $email, $site, ['owner', 'manager', 'media']);
            $aid = (string) $p['p_asset_id'];
            if (!isset($state['media_assets'][$aid]) || $state['media_assets'][$aid]['branch_id'] !== $site) {
                throw new RuntimeException('Access denied (HTTP 403).', 403);
            }
            $a = $state['media_assets'][$aid];
            return ['ok' => true, 'id' => $a['id'], 'bucket' => 'media-library', 'object_path' => $a['object_path'], 'file_name' => $a['file_name'], 'mime_type' => $a['mime_type'], 'byte_size' => $a['byte_size'], 'sha256' => $a['sha256'], 'status' => $a['status']];
        }

        if ($fn === 'schedule_shift') {
            $this->requireRole($state, $email, $site, ['owner','manager']);
            if ($p['employee'] !== 'demo' || count($p) !== 4) throw new RuntimeException('Invalid shift');
            $state['test_shifts'][] = [
                'email'=>'staff@example.invalid', 'starts_at'=>$p['starts'], 'ends_at'=>$p['ends'],
                'mine'=>false, 'clock_in'=>null, 'clock_out'=>null,
            ];
            return [];
        }
        if ($fn === 'workforce_summary') {
            $period = ['user_id'=>'demo','period_start'=>'2026-11-01','period_end'=>'2026-11-30',
                'hours'=>80,'hourly_vnd'=>25000,'base_vnd'=>0,'bonus_vnd'=>500000,'status'=>'approved'];
            return ['employees'=>[['id'=>'demo','email'=>'staff@example.invalid','name'=>'Nguyễn An','code'=>'=TEST']],
                'shifts'=>$state['test_shifts'] ?? [], 'payroll'=>[
                    $period, ['period_start'=>'2026-10-01','period_end'=>'2026-10-31'] + $period,
                    ['status'=>'returned','bonus_vnd'=>111] + $period,
                ]];
        }
        if ($fn === 'managed_revenue_report') {
            $this->requireRole($state, $email, $site, ['owner', 'manager']);
            return ['total'=>150000, 'count'=>2, 'branches'=>[
                ['id'=>$site,'name'=>'Cơ sở A','count'=>1,'total'=>80000],
                ['id'=>'00000000-0000-4000-8000-000000000011','name'=>'Cơ sở B','count'=>1,'total'=>70000],
            ]];
        }
        if ($fn === 'finance_report') {
            if (str_starts_with($p['starts'], '2010-')) {
                return ['count'=>0,'total'=>0,'anomalies'=>0,'can_close'=>true];
            }
            return [
                'count'=>1, 'total'=>80000, 'can_close'=>true,
                'anomalies'=>1, 'issues'=>[[
                    'reference'=>'REF-001', 'type'=>'amount_mismatch',
                    'expected'=>80000, 'received'=>70000, 'time'=>$p['starts'],
                ]],
                'closures'=>$state['finance_closures'] ?? [],
            ];
        }
        if ($fn === 'close_revenue') {
            if (array_key_exists('declared', $p) || array_key_exists('reason', $p) || $p['expected_count'] !== 1) throw new RuntimeException('Invalid closing data');
            if ($p['expected_total'] !== 80000) throw new RuntimeException('Revenue report changed');
            $state['finance_closures'] = [[
                'transaction_count'=>1, 'closed_by_name'=>'Nguyễn An', 'closed_at'=>gmdate('c'),
                'id'=>'test-closure', 'starts_at'=>$p['starts'], 'ends_at'=>$p['ends'],
                'paid_total_vnd'=>80000,
            ]];
            return [];
        }
        if ($fn === 'reconcile_revenue') {
            $this->requireRole($state, $email, $site, ['owner','manager']);
            $state['finance_closures'][0] += [
                'vnpay_total_vnd'=>$p['vnpay_total'], 'review_reason'=>$p['reason'], 'reviewed_at'=>gmdate('c'),
            ];
            return [];
        }
        if ($fn === 'search_customer_collections') {
            $role = $this->requireRole($state, $email, $site, ['owner', 'manager', 'staff']);
            if ($role === 'staff' && empty($state['users'][$email]['memberships'][$site]['photo_support'])) {
                throw new RuntimeException('Access denied (HTTP 403).', 403);
            }
            return ['items' => [], 'total' => 0];
        }

        return [];
    }
}

$origin = 'http://' . ($_SERVER['HTTP_HOST'] ?? '127.0.0.1');
$store = new Phase5StateStore((string) getenv('PHASE5_TEST_STATE'));
$photoDir = (string) getenv('PHASE5_PHOTO_DIR');
$mediaDir = (string) getenv('PHASE5_MEDIA_DIR');
$client = new Phase5FixtureClient($store);
$service = new Phase5FixtureServiceClient($store);
$photoStorage = new Phase5FixtureStorageClient($photoDir, $origin, SupabaseStorageClient::BUCKET, '/__mock/photo-object', $store);
$mediaStorage = new Phase5FixtureStorageClient($mediaDir, $origin, SupabaseStorageClient::MEDIA_BUCKET, '/__mock/media-object', $store);
$settings = ['PHOTORAIN_MODE' => 'auth', 'APP_URL' => $origin, 'VNPAY_TMN_CODE' => 'PHOTORAIN', 'VNPAY_HASH_SECRET' => 'TESTVNPAYSECRETKEY1234567890', 'VNPAY_PAY_URL' => 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html', 'VNPAY_RETURN_URL' => $origin . '/payment-return.php', 'VNPAY_EXPIRE_MINUTES' => '15'];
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
            'svg' => 'image/svg+xml',
            'jpg', 'jpeg' => 'image/jpeg',
            'png' => 'image/png',
            default => 'application/octet-stream',
        };
        header('Content-Type: ' . $mime);
        readfile($file);
        exit;
    }
}

if ($path === '/__mock/media-object') {
    $obj = SupabaseStorageClient::validateMediaObjectPath((string) ($_GET['path'] ?? ''));
    $target = $mediaDir . '/' . str_replace('/', '_', $obj);
    if (!is_file($target)) {
        http_response_code(404);
        exit;
    }
    $meta = @json_decode((string) @file_get_contents($target . '.meta.json'), true);
    header('Content-Type: ' . ($meta['mime_type'] ?? 'application/octet-stream'));
    readfile($target);
    exit;
}

if ($path === '/__test/lock-user') {
    $em = strtolower(trim((string) ($_GET['email'] ?? '')));
    $locked = (($_GET['locked'] ?? '0') === '1');
    $store->transact(static function (array &$s) use ($em, $locked): void {
        if (isset($s['users'][$em])) {
            $s['users'][$em]['locked'] = $locked;
        }
    });
    echo 'ok';
    exit;
}

if ($path === '/__test/fail-next') {
    $target = trim((string) ($_GET['target'] ?? ''));
    $store->transact(static function (array &$s) use ($target): void {
        $s['fail_next'] = $target !== '' ? $target : null;
    });
    echo 'ok';
    exit;
}

if ($path === '/demo-team') {
    $page = 'team';
    $navigation = ['team'=>['Ca làm & tiền lương','users']];
    $demo = DemoRepository::dashboard();
    $shiftSlots = ShiftSchedule::SLOTS;
    require dirname(__DIR__) . '/app/views/admin.php';
    exit;
}
if ($path === '/admin.php') {
    AccessController::handle($config, true, $client, $mediaStorage, $photoStorage, $service);
    exit;
}
if ($path === '/staff.php') {
    AccessController::handle($config, false, $client, $mediaStorage, $photoStorage, $service);
    exit;
}
if ($path === '/api/media/download.php') {
    MediaAssetController::download($settings, $client, $mediaStorage);
    exit;
}

match ($path) {
    '/api/kiosk/pair.php' => KioskApiController::pair($settings, $service),
    '/api/kiosk/orders.php' => KioskApiController::createOrder($settings, $service, $vnpay),
    '/api/kiosk/order-status.php' => KioskApiController::orderStatus($settings, $service),
    '/api/kiosk/upload-photo.php' => PhotoSyncController::uploadPhoto($settings, $service, $photoStorage),
    '/api/payment/vnpay-ipn.php' => PaymentController::handleIpn($settings, $service, $vnpay),
    default => http_response_code(404),
};
