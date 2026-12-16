<?php
declare(strict_types=1);

final class AccessController
{
    public static function handle(
        array $config,
        bool $admin,
        ?SupabaseClient $client = null,
        ?SupabaseStorageClient $mediaStorage = null,
        ?SupabaseStorageClient $photoStorage = null,
        ?SupabaseServiceClient $serviceClient = null
    ): bool {
        $settings = $client ? [] : ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        if (($settings['PHOTORAIN_MODE'] ?? '') === 'demo' && ServerSettings::isDirectLocalRequest()) {
            return false;
        }
        header('Cache-Control: no-store');
        header('Referrer-Policy: no-referrer');
        ini_set('session.use_strict_mode', '1');
        session_name('photorain_staff');
        $secure = ServerSettings::isHttpsRequest();
        session_set_cookie_params([
            'path' => rtrim(str_replace('\\', '/', dirname($_SERVER['SCRIPT_NAME'])), '/') . '/',
            'httponly' => true,
            'secure' => $secure,
            'samesite' => 'Lax',
        ]);
        session_start();
        $_SESSION['csrf'] ??= bin2hex(random_bytes(32));

        $message = '';
        $errorMessage = '';
        $membership = null;
        $branches = [];
        $accounts = [];
        $accountHistory = [];
        $sections = [];
        $workforce = $finance = [];
        $allBranches = false;
        $shiftSlots = ShiftSchedule::SLOTS;
        $kiosks = [];
        $opsBooths = [];
        $opsDevices = [];
        $incidentsList = [];
        $maintenanceLogs = [];
        $inventoryData = ['items' => [], 'movements' => [], 'accessory_units' => []];
        $globalInventoryCatalog = [];
        $printJobs = [];
        $mediaLibrary = ['folders' => [], 'assets' => []];
        $mediaCleanupJobs = [];
        $folderPhotos = [];
        $socialPhotos = [];
        $orders = [];
        $attempts = [];
        $sessions = [];
        $anomalies = [];
        $filters = [];
        $packages = [];
        $packagePrices = [];
        $collectionsSearch = ['items' => [], 'total' => 0];
        $collectionDetail = null;
        $issuedKioskToken = '';
        $issuedBoothName = '';
        $reissuedGalleryUrl = '';
        $reissuedExpiresAt = '';
        $site = '';
        $page = is_string($_GET['page'] ?? null)
            ? $_GET['page']
            : (is_string($_POST['page'] ?? null) ? $_POST['page'] : 'overview');
        $allowedPages = [
            'overview', 'orders', 'photos', 'equipment', 'incidents',
            'inventory', 'media', 'catalogue', 'accounts', 'operations', 'finance',
        ];
        if (!in_array($page, $allowedPages, true)) {
            $page = 'overview';
        }

        $roles = [
            'owner' => 'Chủ cửa hàng',
            'manager' => 'Quản lý',
            'staff' => 'Nhân viên trực ca',
            'technician' => 'Kỹ thuật viên',
            'media' => 'Media',
        ];
        $action = (string) ($_POST['action'] ?? '');

        $ownerOnlyActions = ['account', 'lock', 'unlock', 'update_package_price', 'set_photo_support', 'upsert_branch', 'upsert_inventory_item'];
        $managerAdminActions = [
            'export_payroll', 'booth_status', 'issue_kiosk_token', 'revoke_kiosk_token',
            'release_booth_session', 'upsert_booth', 'upsert_branch_inventory_config', 'delete_media_asset',
        ];
        $techManagerActions = [
            'upsert_booth_device', 'record_booth_inspection', 'claim_incident',
            'update_incident', 'resolve_incident', 'load_booth_supplies',
        ];
        $opsStaffTechActions = ['open_incident', 'report_print_issue', 'create_reprint_job'];
        $stockMoveActions = ['record_stock_movement', 'upsert_accessory_unit'];
        $mediaManageActions = ['add_media_photos', 'remove_media_photo', 'upsert_media_folder', 'upload_media_asset', 'update_media_asset'];
        $photoSupportActions = ['reissue_qr', 'mark_recovery_issue', 'verify_collection_storage'];

        try {
            if (!$secure && !ServerSettings::isLocalLoopback()) {
                throw new RuntimeException('HTTPS required');
            }
            $client ??= new SupabaseClient($settings['SUPABASE_URL'], $settings['SUPABASE_PUBLISHABLE_KEY']);

            if ($_SERVER['REQUEST_METHOD'] === 'POST'
                && (!is_string($_POST['csrf'] ?? null) || !hash_equals($_SESSION['csrf'], $_POST['csrf']))) {
                http_response_code(403);
                throw new RuntimeException('CSRF');
            }
            if ($action === 'logout') {
                $token = $_SESSION['auth']['access_token'] ?? null;
                $_SESSION = [];
                session_destroy();
                if ($token) {
                    $client->logout($token);
                }
                header('Location: ' . ($admin ? 'admin' : 'staff'), true, 303);
                return true;
            }
            if ($action === 'login') {
                $auth = $client->password((string) $_POST['email'], (string) $_POST['password']);
                session_regenerate_id(true);
                $_SESSION = ['csrf' => bin2hex(random_bytes(32))];
                self::saveTokens($auth);
                header('Location: ' . ($admin ? 'admin' : 'staff'), true, 303);
                return true;
            }

            if (isset($_SESSION['auth'])) {
                $auth = $_SESSION['auth'];
                if ($auth['expires_at'] <= time() + 30) {
                    unset($_SESSION['auth']);
                    self::saveTokens($client->refresh($auth['refresh_token']));
                }
                $token = $_SESSION['auth']['access_token'];

                try {
                    $branches = $client->rpc('list_managed_branches', $token);
                } catch (Throwable $ignored) {
                    $branches = $client->select('branches', ['select' => 'id,name', 'order' => 'name,id'], $token);
                }

                $site = (string) ($_POST['branch'] ?? $_GET['branch'] ?? ($branches[0]['id'] ?? ''));
                $assignments = $client->select('branch_memberships', ['select' => 'branch_id,role,photo_support'], $token);
                foreach ($assignments as $row) {
                    if ($row['branch_id'] === $site && isset($roles[$row['role']])
                        && (!$admin || in_array($row['role'], ['owner', 'manager'], true))) {
                        $membership = $row;
                        break;
                    }
                }

                $role = $membership['role'] ?? '';
                $canOps = in_array($role, ['owner', 'manager', 'staff'], true);
                $canEquipment = in_array($role, ['owner', 'manager', 'staff', 'technician'], true);
                $canIncidents = $canEquipment;
                $canInventory = $canEquipment;
                $canMedia = in_array($role, ['owner', 'manager', 'media'], true);
                $canPhotoSupport = in_array($role, ['owner', 'manager'], true)
                    || ($role === 'staff' && !empty($membership['photo_support']));

                $pageAllowed = match ($page) {
                    'orders', 'catalogue', 'finance' => $canOps,
                    'photos' => $canPhotoSupport,
                    'equipment', 'incidents', 'inventory' => $canEquipment,
                    'media' => $canMedia,
                    'accounts' => ($admin && $role === 'owner'),
                    default => true,
                };

                if (!$membership
                    || (in_array($action, ['save_staff_profile','review_payroll'], true) && $role !== 'owner')
                    || (in_array($action, ['schedule_shift','assign_salary_policy','prepare_payroll'], true)
                        && !in_array($role, ['owner','manager'], true))
                    || ($action === 'close_revenue' && !$canOps)
                    || ($action === 'reconcile_revenue' && !in_array($role, ['owner','manager'], true))
                    || !$pageAllowed
                    || (in_array($action, $ownerOnlyActions, true) && (!$admin || $role !== 'owner'))
                    || (in_array($action, $managerAdminActions, true) && (!$admin || !in_array($role, ['owner', 'manager'], true)))
                    || (in_array($action, $techManagerActions, true) && !in_array($role, ['owner', 'manager', 'technician'], true))
                    || (in_array($action, $opsStaffTechActions, true) && !$canEquipment)
                    || (in_array($action, $stockMoveActions, true) && !$canOps)
                    || (in_array($action, $mediaManageActions, true) && !$canMedia)
                    || (in_array($action, $photoSupportActions, true) && !$canPhotoSupport)) {
                    http_response_code(403);
                    throw new RuntimeException('Access denied');
                }

                if ($page === 'media' && $_SERVER['REQUEST_METHOD'] === 'GET' && isset($_GET['social_photo'])) {
                    $id = $_GET['social_photo'];
                    if (!is_string($id) || !preg_match('/^[a-f0-9-]{36}$/Di', $id)) {
                        http_response_code(404);
                        return true;
                    }
                    session_write_close();
                    $photo = $client->rpc('get_social_photo', $token, ['site'=>$site, 'p_id'=>$id]);
                    $path = $photo['object_path'] ?? '';
                    $ext = ['image/png'=>'png','image/jpeg'=>'jpg','image/webp'=>'webp'][$photo['mime_type'] ?? ''] ?? null;
                    if (!$ext || !preg_match('~^[a-f0-9-]{36}/0$~Di', $path)) {
                        http_response_code(404);
                        return true;
                    }
                    $storage = $photoStorage ?? SupabaseStorageClient::fromEnvironment($settings);
                    $bytes = $storage->downloadObject($path);
                    if ($bytes === null || !hash_equals($photo['sha256'], hash('sha256', $bytes))) {
                        http_response_code(404);
                        return true;
                    }
                    $mode = isset($_GET['download']) ? 'attachment' : 'inline';
                    header('Content-Type: ' . $photo['mime_type']);
                    header('X-Content-Type-Options: nosniff');
                    header('Cross-Origin-Resource-Policy: same-origin');
                    header('Content-Disposition: ' . $mode . '; filename="photorain-' . $id . '.' . $ext . '"');
                    echo $bytes;
                    return true;
                }

                if ($page === 'orders' && $_SERVER['REQUEST_METHOD'] === 'GET' && isset($_GET['print_table'])) {
                    try {
                        $printJobs = self::printJobs($client, $token, $site);
                        require __DIR__ . '/../views/partials/print-table.php';
                    } catch (Throwable $ignored) {
                        http_response_code(503);
                    }
                    return true;
                }

                // Perform POST action wrapped cleanly so domain exceptions report gracefully without wiping GET data.
                try {
                    if ($action === 'export_payroll') {
                        $month = $_POST['payroll_month'] ?? '';
                        PayrollCsv::download(
                            $client->rpc('workforce_summary', $token, ['site'=>$site]),
                            array_column($branches, 'name', 'id')[$site] ?? $site,
                            is_string($month) ? $month : ''
                        );
                        return true;
                    }
                    $workActions = [
                        'save_staff_profile' => ['employee','code','full_name'],
                        'schedule_shift' => ['employee','work_date','shift_slot'],
                        'clock_shift' => ['shift','leaving'],
                        'assign_salary_policy' => ['employee','effective','base','hourly','criterion','bonus'],
                        'prepare_payroll' => ['employee','first_day','last_day','kpi_met'],
                        'review_payroll' => ['entry','approve','note'],
                        'close_revenue' => ['starts','ends','expected_total','expected_count'],
                        'reconcile_revenue' => ['closure','vnpay_total','reason'],
                    ];
                    if (isset($workActions[$action])) {
                        $params = ['site'=>$site];
                        foreach ($workActions[$action] as $field) {
                            $value = $_POST[$field] ?? '';
                            if (!is_string($value)) throw new InvalidArgumentException('Giá trị không hợp lệ.');
                            if (in_array($field, ['starts','ends'], true)) {
                                $value = self::localTimestamp($value);
                            } elseif (in_array($field, ['expected_total','expected_count'], true)) {
                                $value = filter_var($value, FILTER_VALIDATE_INT, ['options'=>['min_range'=>0]]);
                                if ($value === false) throw new InvalidArgumentException('Dữ liệu báo cáo không hợp lệ. Hãy tải lại trước khi chốt ca.');
                            } elseif ($field === 'vnpay_total') {
                                $value = filter_var($value, FILTER_VALIDATE_INT, ['options'=>['min_range'=>0]]);
                                if ($value === false) throw new InvalidArgumentException('Số tiền trên báo cáo VNPay phải là số nguyên không âm.');
                            } elseif ($field === 'reason') {
                                $value = trim($value);
                            } elseif (in_array($field, ['leaving','kpi_met','approve'], true)) {
                                $value = $value === '1';
                            }
                            $params[$field] = $value;
                        }
                        if ($action === 'schedule_shift') {
                            $params += ShiftSchedule::times($params['work_date'], $params['shift_slot']);
                            unset($params['work_date'], $params['shift_slot']);
                        }
                        $client->rpc($action, $token, $params);
                        $message = match ($action) {
                            'schedule_shift' => 'Đã phân ca cho nhân viên.',
                            'close_revenue' => 'Đã chốt ca theo các giao dịch thanh toán thành công.',
                            'reconcile_revenue' => 'Đã lưu kết quả đối soát VNPay.',
                            default => 'Đã ghi nhận.',
                        };
                    }
                    // --- Phase 2 owner actions ---
                    if ($action === 'account') {
                        $client->account($token, [
                            'site' => $site,
                            'employee_email' => (string) $_POST['email'],
                            'assigned_role' => (string) $_POST['role'],
                            'disable' => isset($_POST['locked']),
                        ]);
                        $message = 'Đã lưu phân quyền tại cơ sở.';
                    }
                    if ($action === 'lock' || $action === 'unlock') {
                        $client->lockEmployee($token, (string) $_POST['email'], $action === 'lock');
                        $message = 'Đã cập nhật trạng thái tài khoản.';
                    }
                    if ($action === 'set_photo_support') {
                        $client->rpc('set_photo_support', $token, [
                            'site' => $site,
                            'employee_email' => (string) ($_POST['email'] ?? ''),
                            'enabled' => (($_POST['enabled'] ?? '0') === '1'),
                        ]);
                        $message = 'Đã cập nhật quyền hỗ trợ ảnh khách.';
                    }

                    // --- Phase 3 management actions ---
                    if ($action === 'booth_status') {
                        $client->rpc('set_booth_operational_status', $token, [
                            'site' => $site,
                            'target_booth' => (string) ($_POST['booth_id'] ?? ''),
                            'next_status' => (string) ($_POST['operational_status'] ?? ''),
                        ]);
                        $message = 'Đã cập nhật trạng thái hoạt động của máy chụp.';
                    }
                    if ($action === 'issue_kiosk_token') {
                        $rawKioskToken = KioskAuth::generateToken();
                        $client->rpc('issue_kiosk_token', $token, [
                            'site' => $site,
                            'target_booth' => (string) ($_POST['booth_id'] ?? ''),
                            'new_token_hash' => KioskAuth::hashToken($rawKioskToken),
                            'token_label' => (string) ($_POST['token_label'] ?? ''),
                        ]);
                        $issuedKioskToken = $rawKioskToken;
                        $issuedBoothName = (string) ($_POST['booth_label'] ?? '');
                        $message = 'Đã cấp mã kích hoạt Kiosk mới. Sao chép ngay vì mã chỉ hiển thị một lần.';
                    }
                    if ($action === 'revoke_kiosk_token') {
                        $client->rpc('revoke_kiosk_token', $token, [
                            'site' => $site,
                            'target_booth' => (string) ($_POST['booth_id'] ?? ''),
                        ]);
                        $message = 'Đã thu hồi mã kích hoạt Kiosk.';
                    }
                    if ($action === 'release_booth_session') {
                        $client->rpc('release_booth_session', $token, [
                            'site' => $site,
                            'target_booth' => (string) ($_POST['booth_id'] ?? ''),
                        ]);
                        $message = 'Đã giải phóng lượt chụp đang giữ máy.';
                    }
                    if ($action === 'update_package_price') {
                        $client->rpc('upsert_package_price', $token, [
                            'site' => $site,
                            'p_package_code' => (string) ($_POST['package_code'] ?? ''),
                            'p_base_price_vnd' => (int) ($_POST['base_price_vnd'] ?? 0),
                            'p_extra_copy_price_vnd' => (int) ($_POST['extra_copy_price_vnd'] ?? 0),
                            'p_is_active' => isset($_POST['is_active']),
                        ]);
                        $message = 'Đã cập nhật bảng giá dịch vụ mới (không ảnh hưởng đơn đã tạo).';
                    }

                    // --- Phase 4 photo support actions ---
                    $selectedCollectionId = trim((string) ($_POST['collection_id'] ?? $_GET['collection'] ?? ''));
                    if ($action === 'reissue_qr' && $selectedCollectionId !== '') {
                        $rawGalleryToken = KioskAuth::generateToken();
                        $res = $client->rpc('reissue_gallery_link', $token, [
                            'site' => $site,
                            'p_collection_id' => $selectedCollectionId,
                            'p_new_token_hash' => KioskAuth::hashToken($rawGalleryToken),
                            'p_reason' => (string) ($_POST['reason'] ?? 'unreadable_qr'),
                            'p_verification_method' => (string) ($_POST['verification_method'] ?? 'payment_proof'),
                            'p_note' => (string) ($_POST['verification_note'] ?? ''),
                        ]);
                        $reissuedGalleryUrl = ServerSettings::publicBaseUrl($settings) . '/gallery?token=' . $rawGalleryToken;
                        $reissuedExpiresAt = (string) ($res['expires_at'] ?? '');
                        $message = 'Đã thu hồi liên kết cũ, cấp lại QR mới (giữ nguyên hạn gốc 7 ngày) và ghi nhật ký audit.';
                    }
                    if ($action === 'mark_recovery_issue' && $selectedCollectionId !== '') {
                        $client->rpc('mark_collection_recovery_issue', $token, [
                            'site' => $site,
                            'p_collection_id' => $selectedCollectionId,
                            'p_issue' => (string) ($_POST['recovery_issue'] ?? 'local_copy_lost'),
                        ]);
                        $message = 'Đã cập nhật tình trạng khôi phục bộ ảnh.';
                    }
                    if ($action === 'verify_collection_storage' && $selectedCollectionId !== '') {
                        $detail = $client->rpc('get_customer_collection_detail', $token, [
                            'site' => $site,
                            'p_collection_id' => $selectedCollectionId,
                        ]);
                        if (!empty($detail['found'])) {
                            $isExpired = !empty($detail['expired_cleaned_at'])
                                || (!empty($detail['expires_at']) && strtotime((string) $detail['expires_at']) <= time());
                            if ($isExpired) {
                                $message = 'Bộ ảnh đã hết hạn lưu trữ 7 ngày hoặc đã được dọn dẹp, không còn trong phạm vi khôi phục.';
                            } else {
                                $storage = $photoStorage ?? SupabaseStorageClient::fromEnvironment($settings);
                                $service = $serviceClient ?? SupabaseServiceClient::fromEnvironment($settings);
                                $missingFound = 0;
                                foreach ((array) ($detail['files'] ?? []) as $fileRow) {
                                    if (($fileRow['state'] ?? '') === 'stored') {
                                        $check = $storage->verifyObjectIntegrity(
                                            (string) ($fileRow['object_path'] ?? ''),
                                            isset($fileRow['mime_type']) ? (string) $fileRow['mime_type'] : null,
                                            isset($fileRow['byte_size']) ? (int) $fileRow['byte_size'] : null,
                                            isset($fileRow['sha256']) ? (string) $fileRow['sha256'] : null,
                                            true
                                        );
                                        if (!$check['ok']) {
                                            $service->rpc('kiosk_mark_media_missing', [
                                                'p_collection_id' => $selectedCollectionId,
                                                'p_slot' => (string) $fileRow['slot'],
                                            ]);
                                            $missingFound++;
                                        }
                                    }
                                }
                                $message = $missingFound > 0
                                    ? "Phát hiện {$missingFound} tệp bị mất hoặc sai lệch checksum/dung lượng trên Storage và đã đánh dấu thiếu để xử lý."
                                    : 'Đã kiểm tra trực tiếp Supabase Storage (tồn tại, MIME, dung lượng, SHA-256): toàn bộ tệp đã lưu đều khớp.';
                            }
                        }
                    }

                    // --- Phase 5 branches, booths & devices actions ---
                    if ($action === 'upsert_branch') {
                        $branchId = trim((string) ($_POST['edit_branch_id'] ?? ''));
                        $res = $client->rpc('upsert_branch', $token, [
                            'p_branch_id' => $branchId !== '' ? $branchId : null,
                            'p_code' => (string) ($_POST['code'] ?? ''),
                            'p_name' => (string) ($_POST['name'] ?? ''),
                            'p_address' => (string) ($_POST['address'] ?? ''),
                            'p_phone' => (string) ($_POST['phone'] ?? ''),
                            'p_status' => (string) ($_POST['operating_status'] ?? 'active'),
                        ]);
                        if ($branchId === '' && !empty($res['branch_id'])) {
                            $site = (string) $res['branch_id'];
                        }
                        try {
                            $branches = $client->rpc('list_managed_branches', $token);
                        } catch (Throwable $ignored) {}
                        $message = $branchId === '' ? 'Đã thêm cơ sở mới.' : 'Đã cập nhật thông tin cơ sở.';
                    }
                    if ($action === 'upsert_booth') {
                        $editBoothId = trim((string) ($_POST['booth_id'] ?? ''));
                        $client->rpc('upsert_booth', $token, [
                            'site' => $site,
                            'p_booth_id' => $editBoothId !== '' ? $editBoothId : null,
                            'p_code' => (string) ($_POST['code'] ?? ''),
                            'p_display_name' => (string) ($_POST['display_name'] ?? ''),
                            'p_concept' => (string) ($_POST['concept'] ?? ''),
                            'p_description' => (string) ($_POST['description'] ?? ''),
                            'p_min_paper' => (int) ($_POST['min_paper_required'] ?? 8),
                            'p_min_ink' => (int) ($_POST['min_ink_required'] ?? 5),
                            'p_paper_per_copy' => (int) ($_POST['paper_per_copy'] ?? 1),
                            'p_ink_per_copy' => (float) ($_POST['ink_percent_per_copy'] ?? 0),
                        ]);
                        $message = 'Đã lưu thông tin phòng & máy chụp.';
                    }
                    if ($action === 'upsert_booth_device') {
                        $deviceId = trim((string) ($_POST['device_id'] ?? ''));
                        $targetBooth = trim((string) ($_POST['booth_id'] ?? ''));
                        $client->rpc('upsert_booth_device', $token, [
                            'site' => $site,
                            'p_device_id' => $deviceId !== '' ? $deviceId : null,
                            'p_booth_id' => $targetBooth !== '' ? $targetBooth : null,
                            'p_code' => (string) ($_POST['code'] ?? ''),
                            'p_name' => (string) ($_POST['name'] ?? ''),
                            'p_device_type' => (string) ($_POST['device_type'] ?? 'camera'),
                            'p_serial' => (string) ($_POST['serial_number'] ?? ''),
                            'p_status' => (string) ($_POST['status'] ?? 'ready'),
                            'p_note' => (string) ($_POST['technical_note'] ?? ''),
                            'p_purchased_at' => ($d = trim((string) ($_POST['purchased_at'] ?? ''))) !== '' ? $d : null,
                            'p_activated_at' => ($a = trim((string) ($_POST['activated_at'] ?? ''))) !== '' ? $a : null,
                        ]);
                        $message = $deviceId !== '' && ($_POST['status'] ?? '') === 'ready'
                            ? 'Đã lưu thiết bị ở trạng thái Sẵn sàng. Để mở lại phòng đang bảo trì, chọn Sẵn sàng trên thẻ máy chụp rồi nhấn Lưu kiểm tra.'
                            : 'Đã lưu thông tin thiết bị.';
                    }
                    if ($action === 'record_booth_inspection') {
                        $client->rpc('record_booth_inspection', $token, [
                            'site' => $site,
                            'p_booth_id' => (string) ($_POST['booth_id'] ?? ''),
                            'p_next_status' => (string) ($_POST['next_status'] ?? 'ready'),
                            'p_paper' => (int) ($_POST['paper_remaining'] ?? 0),
                            'p_ink' => (int) ($_POST['ink_remaining_percent'] ?? 0),
                            'p_note' => (string) ($_POST['note'] ?? ''),
                        ]);
                        $message = 'Đã ghi nhận kiểm tra kỹ thuật và cập nhật tình trạng máy.';
                    }
                    if ($action === 'load_booth_supplies') {
                        $client->rpc('load_booth_supplies', $token, [
                            'site' => $site,
                            'p_booth_id' => (string) ($_POST['booth_id'] ?? ''),
                            'p_item_id' => (string) ($_POST['item_id'] ?? ''),
                            'p_quantity' => (int) ($_POST['warehouse_qty'] ?? 0),
                            'p_target_kind' => (string) ($_POST['target_kind'] ?? 'paper'),
                            'p_units_added' => (int) ($_POST['units_added'] ?? 0),
                            'p_note' => (string) ($_POST['note'] ?? ''),
                            'p_idempotency_key' => self::nullIfEmpty(trim((string) ($_POST['idempotency_key'] ?? ''))),
                        ]);
                        $message = 'Đã nạp vật tư từ kho vào máy chụp (đồng bộ tồn kho & bộ đếm máy).';
                    }

                    // --- Phase 5 UC04 Incident actions ---
                    if ($action === 'open_incident') {
                        $devId = trim((string) ($_POST['device_id'] ?? ''));
                        $client->rpc('open_booth_incident', $token, [
                            'site' => $site,
                            'p_booth_id' => (string) ($_POST['booth_id'] ?? ''),
                            'p_device_id' => $devId !== '' ? $devId : null,
                            'p_order_code' => (string) ($_POST['order_code'] ?? ''),
                            'p_severity' => (string) ($_POST['severity'] ?? 'medium'),
                            'p_summary' => (string) ($_POST['summary'] ?? ''),
                            'p_pause_booth' => isset($_POST['pause_booth']),
                        ]);
                        $message = 'Đã mở phiếu báo sự cố thiết bị.';
                    }
                    if ($action === 'claim_incident') {
                        $client->rpc('claim_booth_incident', $token, [
                            'site' => $site,
                            'p_incident_id' => (string) ($_POST['incident_id'] ?? ''),
                            'p_note' => (string) ($_POST['note'] ?? ''),
                        ]);
                        $message = 'Đã tiếp nhận xử lý phiếu sự cố.';
                    }
                    if ($action === 'update_incident') {
                        $paperRaw = trim((string) ($_POST['paper_remaining'] ?? ''));
                        $inkRaw = trim((string) ($_POST['ink_remaining_percent'] ?? ''));
                        $client->rpc('update_booth_incident', $token, [
                            'site' => $site,
                            'p_incident_id' => (string) ($_POST['incident_id'] ?? ''),
                            'p_next_status' => (string) ($_POST['next_status'] ?? 'in_progress'),
                            'p_note' => (string) ($_POST['note'] ?? ''),
                            'p_paper' => $paperRaw !== '' ? (int) $paperRaw : null,
                            'p_ink' => $inkRaw !== '' ? (int) $inkRaw : null,
                        ]);
                        $message = 'Đã cập nhật nhật ký xử lý sự cố.';
                    }
                    if ($action === 'resolve_incident') {
                        $paperRaw = trim((string) ($_POST['paper_remaining'] ?? ''));
                        $inkRaw = trim((string) ($_POST['ink_remaining_percent'] ?? ''));
                        $client->rpc('resolve_booth_incident', $token, [
                            'site' => $site,
                            'p_incident_id' => (string) ($_POST['incident_id'] ?? ''),
                            'p_resolution_note' => (string) ($_POST['resolution_note'] ?? ''),
                            'p_paper' => $paperRaw !== '' ? (int) $paperRaw : null,
                            'p_ink' => $inkRaw !== '' ? (int) $inkRaw : null,
                            'p_return_booth_ready' => isset($_POST['return_booth_ready']),
                        ]);
                        $message = 'Đã đóng phiếu sự cố.';
                    }

                    // --- Phase 5 Inventory & Print Job actions ---
                    if ($action === 'upsert_inventory_item') {
                        $itemId = trim((string) ($_POST['item_id'] ?? ''));
                        $convRaw = trim((string) ($_POST['booth_units_per_stock_unit'] ?? ''));
                        $client->rpc('upsert_inventory_item', $token, [
                            'site' => $site,
                            'p_item_id' => $itemId !== '' ? $itemId : null,
                            'p_sku' => (string) ($_POST['sku'] ?? ''),
                            'p_name' => (string) ($_POST['name'] ?? ''),
                            'p_item_type' => (string) ($_POST['item_type'] ?? 'consumable'),
                            'p_category' => (string) ($_POST['category_name'] ?? ''),
                            'p_unit' => (string) ($_POST['unit'] ?? 'chiếc'),
                            'p_spec' => (string) ($_POST['specification'] ?? ''),
                            'p_tracking_method' => (string) ($_POST['tracking_method'] ?? 'quantity'),
                            'p_minimum_qty' => (int) ($_POST['minimum_quantity'] ?? 10),
                            'p_opening_qty' => (int) ($_POST['opening_qty'] ?? 0),
                            'p_is_active' => isset($_POST['is_active']) || $itemId === '',
                            'p_supply_kind' => self::nullIfEmpty(trim((string) ($_POST['supply_kind'] ?? ''))),
                            'p_booth_units_per_stock_unit' => $convRaw !== '' ? (int) $convRaw : null,
                        ]);
                        $message = 'Đã lưu danh mục vật tư / phụ kiện dùng chung.';
                    }
                    if ($action === 'upsert_branch_inventory_config') {
                        $client->rpc('upsert_branch_inventory_config', $token, [
                            'site' => $site,
                            'p_item_id' => (string) ($_POST['item_id'] ?? ''),
                            'p_minimum_qty' => (int) ($_POST['minimum_quantity'] ?? 10),
                            'p_opening_qty' => (int) ($_POST['opening_qty'] ?? 0),
                        ]);
                        $message = 'Đã cập nhật cấu hình tồn kho cơ sở.';
                    }
                    if ($action === 'record_stock_movement') {
                        $reason = (string) ($_POST['reason'] ?? 'usage');
                        if ($role === 'staff' && !in_array($reason, ['usage', 'damaged'], true)) {
                            http_response_code(403);
                            throw new RuntimeException('Access denied', 403);
                        }
                        $qty = filter_var($_POST['quantity'] ?? '', FILTER_VALIDATE_INT,
                            ['options'=>['min_range'=>1, 'max_range'=>2147483647]]);
                        if ($qty === false) {
                            throw new InvalidArgumentException('Số lượng phải là số nguyên dương.');
                        }
                        $direction = (string) ($_POST['direction'] ?? 'out');
                        $delta = 0;
                        $damagedDelta = 0;
                        if ($reason === 'receipt') {
                            $delta = $qty;
                        } elseif ($reason === 'usage') {
                            $delta = -$qty;
                        } elseif ($reason === 'damaged') {
                            $damagedDelta = $qty;
                            $delta = -$qty;
                        } else {
                            if (!in_array($direction, ['in','out'], true)) {
                                throw new InvalidArgumentException('Hãy chọn chiều tăng hoặc giảm.');
                            }
                            $delta = $direction === 'in' ? $qty : -$qty;
                        }
                        $client->rpc('record_stock_movement', $token, [
                            'site' => $site,
                            'p_item_id' => (string) ($_POST['item_id'] ?? ''),
                            'p_reason' => $reason,
                            'p_delta' => $delta,
                            'p_damaged_delta' => $damagedDelta,
                            'p_note' => (string) ($_POST['note'] ?? ''),
                            'p_idempotency_key' => self::nullIfEmpty(trim((string) ($_POST['idempotency_key'] ?? ''))),
                        ]);
                        $message = 'Đã ghi nhận biến động kho nguyên tử.';
                    }
                    if ($action === 'upsert_accessory_unit') {
                        $unitId = trim((string) ($_POST['unit_id'] ?? ''));
                        $client->rpc('upsert_accessory_unit', $token, [
                            'site' => $site,
                            'p_unit_id' => $unitId !== '' ? $unitId : null,
                            'p_item_id' => (string) ($_POST['item_id'] ?? ''),
                            'p_accessory_code' => (string) ($_POST['accessory_code'] ?? ''),
                            'p_status' => (string) ($_POST['status'] ?? 'available'),
                            'p_condition_note' => (string) ($_POST['condition_note'] ?? ''),
                            'p_acquired_at' => self::nullIfEmpty(trim((string) ($_POST['acquired_at'] ?? ''))),
                        ]);
                        $message = 'Đã cập nhật đơn vị phụ kiện.';
                    }
                    if ($action === 'report_print_issue') {
                        $printed = filter_var($_POST['printed_copies'] ?? null, FILTER_VALIDATE_INT);
                        $wasted = filter_var($_POST['wasted_copies'] ?? null, FILTER_VALIDATE_INT);
                        if ($printed === false || $wasted === false) {
                            throw new InvalidArgumentException('Nhập số bản đạt và số tờ hỏng bằng số nguyên.');
                        }
                        $client->rpc('report_print_issue', $token, [
                            'site' => $site,
                            'p_print_job_id' => (string) ($_POST['print_job_id'] ?? ''),
                            'p_printed_copies' => $printed,
                            'p_wasted_copies' => $wasted,
                            'p_error_description' => (string) ($_POST['error_description'] ?? ''),
                        ]);
                        $message = 'Đã ghi nhận lỗi in và cập nhật vật tư theo số bản đã dùng.';
                    }
                    if ($action === 'create_reprint_job') {
                        $reprint = $client->rpc('request_reprint', $token, [
                            'p_request_key' => (string) ($_POST['request_key'] ?? ''),
                            'site' => $site,
                            'p_session_id' => (string) ($_POST['session_id'] ?? ''),
                            'p_copies' => (int) ($_POST['copies'] ?? 1),
                            'p_note' => (string) ($_POST['note'] ?? ''),
                        ]);
                        if (($reprint['status'] ?? '') === 'printed') {
                            $message = 'Đã mô phỏng in lại ' . (int) $reprint['printed_copies'] . ' bản.';
                        } else {
                            $errorMessage = $message = 'In lại thất bại. Kiểm tra máy và vật tư trước khi thử lại.';
                        }
                    }

                    // --- Phase 5 Media Library actions ---
                    if (in_array($action, ['add_media_photos', 'remove_media_photo'], true)) {
                        $folderId = $_POST['folder_id'] ?? '';
                        $ids = $_POST['photos'] ?? [];
                        if (!is_array($ids) || !$ids || ($action === 'remove_media_photo' && count($ids) !== 1)) {
                            throw new InvalidArgumentException('Vui lòng chọn ảnh.');
                        }
                        foreach ($folderId === '' ? $ids : array_merge($ids, [$folderId]) as $id) {
                            if (!is_string($id) || !preg_match('/^[a-f0-9-]{36}$/Di', $id)) {
                                throw new InvalidArgumentException('Ảnh hoặc thư mục không hợp lệ.');
                            }
                        }
                        $client->rpc('set_media_photos', $token, [
                            'site' => $site, 'p_folder_id' => $folderId ?: null,
                            'p_ids' => array_values($ids), 'p_add' => $action === 'add_media_photos',
                        ]);
                        header('Location: ?' . http_build_query(['page'=>'media', 'branch'=>$site, 'folder'=>$folderId]) . '#media-list', true, 303);
                        return true;
                    }
                    if ($action === 'upsert_media_folder') {
                        $folderId = trim((string) ($_POST['folder_id'] ?? ''));
                        $parentId = trim((string) ($_POST['parent_folder_id'] ?? ''));
                        $client->rpc('upsert_media_folder', $token, [
                            'site' => $site,
                            'p_folder_id' => $folderId !== '' ? $folderId : null,
                            'p_parent_id' => $parentId !== '' ? $parentId : null,
                            'p_name' => (string) ($_POST['name'] ?? ''),
                            'p_description' => (string) ($_POST['description'] ?? ''),
                        ]);
                        $message = 'Đã lưu thư mục kho tư liệu.';
                    }
                    if ($action === 'upload_media_asset') {
                        $file = $_FILES['media_file'] ?? null;
                        if (!is_array($file) || ($file['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_OK || !is_string($file['tmp_name'] ?? null)) {
                            throw new InvalidArgumentException('Vui lòng chọn tệp tư liệu hợp lệ.');
                        }
                        $binary = @file_get_contents($file['tmp_name']);
                        if (!is_string($binary)) {
                            throw new InvalidArgumentException('Không đọc được tệp tư liệu tải lên.');
                        }
                        $meta = MediaAssetValidator::validate($binary, (string) ($file['name'] ?? 'asset'));
                        $objectPath = strtolower($site) . '/' . self::uuidV4() . '.' . $meta['extension'];
                        $folderId = trim((string) ($_POST['folder_id'] ?? ''));
                        $assetName = trim((string) ($_POST['name'] ?? '')) ?: pathinfo($meta['file_name'], PATHINFO_FILENAME);
                        $assetKind = (string) ($_POST['asset_kind'] ?? 'decoration');

                        // Step 1: validate DB ownership/folder/name/path before touching Storage.
                        $client->rpc('prepare_media_asset_upload', $token, [
                            'site' => $site,
                            'p_folder_id' => $folderId !== '' ? $folderId : null,
                            'p_name' => $assetName,
                            'p_asset_kind' => $assetKind,
                            'p_object_path' => $objectPath,
                        ]);

                        $mStorage = $mediaStorage ?? SupabaseStorageClient::forMediaLibrary($settings);
                        $mStorage->uploadObject($objectPath, $binary, $meta['mime_type'], false);
                        $integrity = $mStorage->verifyObjectIntegrity($objectPath, $meta['mime_type'], $meta['byte_size'], $meta['sha256'], true);
                        if (empty($integrity['ok'])) {
                            try {
                                $mStorage->deleteObjects([$objectPath]);
                            } catch (Throwable $cleanupErr) {
                                try {
                                    $client->rpc('record_media_cleanup_failure', $token, [
                                        'site' => $site,
                                        'p_asset_id' => null,
                                        'p_object_path' => $objectPath,
                                        'p_reason' => 'upload_rollback_failed',
                                        'p_error' => $cleanupErr->getMessage(),
                                    ]);
                                } catch (Throwable $ignored) {}
                            }
                            throw new RuntimeException('Không xác minh được tệp trên media-library.');
                        }
                        try {
                            $client->rpc('create_media_asset', $token, [
                                'site' => $site,
                                'p_folder_id' => $folderId !== '' ? $folderId : null,
                                'p_name' => $assetName,
                                'p_asset_kind' => $assetKind,
                                'p_description' => (string) ($_POST['description'] ?? ''),
                                'p_file_name' => $meta['file_name'],
                                'p_mime_type' => $meta['mime_type'],
                                'p_byte_size' => $meta['byte_size'],
                                'p_sha256' => $meta['sha256'],
                                'p_object_path' => $objectPath,
                            ]);
                        } catch (Throwable $dbErr) {
                            try {
                                $mStorage->deleteObjects([$objectPath]);
                            } catch (Throwable $cleanupErr) {
                                try {
                                    $client->rpc('record_media_cleanup_failure', $token, [
                                        'site' => $site,
                                        'p_asset_id' => null,
                                        'p_object_path' => $objectPath,
                                        'p_reason' => 'upload_rollback_failed',
                                        'p_error' => $cleanupErr->getMessage(),
                                    ]);
                                } catch (Throwable $ignored) {}
                                throw new RuntimeException('upload_rollback_failed', 0, $dbErr);
                            }
                            throw $dbErr;
                        }
                        $message = 'Đã tải lên tư liệu vào kho private media-library.';
                    }
                    if ($action === 'update_media_asset') {
                        $folderId = trim((string) ($_POST['folder_id'] ?? ''));
                        $client->rpc('update_media_asset', $token, [
                            'site' => $site,
                            'p_asset_id' => (string) ($_POST['asset_id'] ?? ''),
                            'p_folder_id' => $folderId !== '' ? $folderId : null,
                            'p_name' => (string) ($_POST['name'] ?? ''),
                            'p_asset_kind' => (string) ($_POST['asset_kind'] ?? 'decoration'),
                            'p_description' => (string) ($_POST['description'] ?? ''),
                            'p_status' => (string) ($_POST['status'] ?? 'active'),
                        ]);
                        $message = 'Đã cập nhật thông tin tư liệu.';
                    }
                    if ($action === 'delete_media_asset') {
                        $assetId = (string) ($_POST['asset_id'] ?? '');
                        $begin = $client->rpc('begin_delete_media_asset', $token, [
                            'site' => $site,
                            'p_asset_id' => $assetId,
                        ]);
                        $objectPath = (string) ($begin['object_path'] ?? '');
                        if ($objectPath !== '') {
                            $mStorage = $mediaStorage ?? SupabaseStorageClient::forMediaLibrary($settings);
                            try {
                                $mStorage->deleteObjects([$objectPath]);
                            } catch (Throwable $storageErr) {
                                try {
                                    $client->rpc('record_media_cleanup_failure', $token, [
                                        'site' => $site,
                                        'p_asset_id' => $assetId,
                                        'p_object_path' => $objectPath,
                                        'p_reason' => 'delete_failed',
                                        'p_error' => $storageErr->getMessage(),
                                    ]);
                                } catch (Throwable $ignored) {}
                                throw new RuntimeException('delete_storage_failed', 0, $storageErr);
                            }
                        }
                        $client->rpc('finalize_delete_media_asset', $token, [
                            'site' => $site,
                            'p_asset_id' => $assetId,
                        ]);
                        $message = 'Đã xóa tư liệu khỏi kho và Storage.';
                    }
                } catch (Throwable $actionError) {
                    if ($actionError->getCode() === 403 || str_contains($actionError->getMessage(), 'Access denied')) {
                        http_response_code(403);
                        throw $actionError;
                    }
                    $errorMessage = self::friendlyError($actionError);
                    $message = $errorMessage;
                }

                // --- Read scoped workspace data ---
                if ($page === 'operations') {
                    $workforce = $client->rpc('workforce_summary', $token, ['site'=>$site]);
                }
                if ($page === 'finance') {
                    $today = new DateTimeImmutable('today', new DateTimeZone('Asia/Ho_Chi_Minh'));
                    $from = is_string($_GET['starts'] ?? null) ? $_GET['starts'] : $today->format('Y-m-d\T00:00');
                    $until = is_string($_GET['ends'] ?? null) ? $_GET['ends'] : $today->modify('+1 day')->format('Y-m-d\T00:00');
                    $allBranches = in_array($role, ['owner','manager'], true) && ($_GET['scope'] ?? '') === 'all';
                    $report = $allBranches ? 'managed_revenue_report' : 'finance_report';
                    $finance = $client->rpc($report, $token, ['site'=>$site,
                        'starts'=>self::localTimestamp($from), 'ends'=>self::localTimestamp($until)]);
                }
                if ($admin && $role === 'owner') {
                    try {
                        $accounts = $client->rpc('branch_accounts_with_support', $token, ['site' => $site]);
                    } catch (Throwable $ignored) {
                        $accounts = $client->branchAccounts($token, $site);
                    }
                }

                if ($page === 'accounts' && $admin && $role === 'owner') {
                    $accountHistory = $client->rpc('account_change_history', $token, ['site'=>$site]);
                }

                // Phase 2 compatibility / Phase 6 shift preview.
                try {
                    $sections['Ca làm'] = array_column($client->select('staff_shifts', [
                        'select' => 'starts_at',
                        'branch_id' => 'eq.' . $site,
                        'order' => 'starts_at.desc',
                        'limit' => 20,
                    ], $token), 'starts_at');
                } catch (Throwable $ignored) {}

                if ($canOps) {
                    try {
                        $kiosks = $client->rpc('branch_kiosks', $token, ['site' => $site]);
                    } catch (Throwable $ignored) {
                        $kiosks = [];
                    }
                    try {
                        $orders = $client->select('service_orders', [
                            'select' => 'id,code,booth_id,amount_vnd,print_copies,status,package_name_snapshot,filter_name_snapshot,reconciliation_required,created_at,paid_at',
                            'branch_id' => 'eq.' . $site,
                            'order' => 'created_at.desc',
                            'limit' => 30,
                        ], $token);
                    } catch (Throwable $ignored) {
                        $orders = [];
                    }
                    try {
                        $attempts = $client->select('payment_attempts', [
                            'select' => 'order_id,merchant_reference,provider_reference,amount_vnd,status,provider_response_code,paid_at,expires_at,created_at',
                            'order' => 'created_at.desc',
                            'limit' => 40,
                        ], $token);
                    } catch (Throwable $ignored) {
                        $attempts = [];
                    }
                    try {
                        $sessions = $client->select('photo_sessions', [
                            'select' => 'id,code,order_id,booth_id,status,issued_at,capture_started_at,completed_at',
                            'branch_id' => 'eq.' . $site,
                            'order' => 'issued_at.desc',
                            'limit' => 30,
                        ], $token);
                    } catch (Throwable $ignored) {
                        $sessions = [];
                    }
                    try {
                        $anomalies = $client->select('payment_anomalies', [
                            'select' => 'merchant_reference,provider_reference,anomaly_type,expected_amount_vnd,received_amount_vnd,provider_response_code,detail,resolved,recorded_at',
                            'branch_id' => 'eq.' . $site,
                            'order' => 'recorded_at.desc',
                            'limit' => 25,
                        ], $token);
                    } catch (Throwable $ignored) {
                        $anomalies = [];
                    }
                }

                // Phase 5 operational reads
                if ($canEquipment && in_array($page, ['overview', 'equipment', 'incidents', 'inventory', 'orders'], true)) {
                    try {
                        $opsBooths = $client->rpc('list_branch_operations_booths', $token, [
                            'site' => $site,
                            'p_query' => ($page === 'equipment' && trim((string) ($_GET['bq'] ?? '')) !== '') ? trim((string) $_GET['bq']) : null,
                            'p_status' => ($page === 'equipment' && trim((string) ($_GET['bstatus'] ?? '')) !== '') ? trim((string) $_GET['bstatus']) : null,
                        ]);
                    } catch (Throwable $ignored) {
                        $opsBooths = [];
                    }
                }
                if ($canEquipment && in_array($page, ['equipment', 'incidents'], true)) {
                    try {
                        $opsDevices = $client->rpc('list_branch_devices', $token, [
                            'site' => $site,
                            'p_booth_id' => ($bf = trim((string) ($_GET['booth'] ?? ''))) !== '' ? $bf : null,
                            'p_device_type' => ($dt = trim((string) ($_GET['dtype'] ?? ''))) !== '' ? $dt : null,
                            'p_status' => ($ds = trim((string) ($_GET['dstatus'] ?? ''))) !== '' ? $ds : null,
                        ]);
                    } catch (Throwable $ignored) {
                        $opsDevices = [];
                    }
                    try {
                        $maintenanceLogs = $client->rpc('list_maintenance_logs', $token, [
                            'site' => $site,
                            'p_booth_id' => ($bf = trim((string) ($_GET['booth'] ?? ''))) !== '' ? $bf : null,
                            'p_limit' => 30,
                        ]);
                    } catch (Throwable $ignored) {
                        $maintenanceLogs = [];
                    }
                }
                if ($canIncidents && in_array($page, ['overview', 'incidents', 'equipment'], true)) {
                    try {
                        $incidentsList = $client->rpc('list_booth_incidents', $token, [
                            'site' => $site,
                            'p_status' => ($page === 'incidents' && ($ist = trim((string) ($_GET['istatus'] ?? ''))) !== '') ? $ist : null,
                            'p_booth_id' => ($page === 'incidents' && ($ib = trim((string) ($_GET['booth'] ?? ''))) !== '') ? $ib : null,
                        ]);
                    } catch (Throwable $ignored) {
                        $incidentsList = [];
                    }
                }
                if ($canInventory && in_array($page, ['overview', 'inventory', 'equipment'], true)) {
                    try {
                        $inventoryData = $client->rpc('list_branch_inventory', $token, [
                            'site' => $site,
                            'p_query' => ($page === 'inventory' && ($iq = trim((string) ($_GET['iq'] ?? ''))) !== '') ? $iq : null,
                            'p_item_type' => ($page === 'inventory' && ($it = trim((string) ($_GET['itype'] ?? ''))) !== '') ? $it : null,
                            'p_low_only' => ($page === 'inventory' && !empty($_GET['low_only'])),
                        ]);
                    } catch (Throwable $ignored) {
                        $inventoryData = ['items' => [], 'movements' => [], 'accessory_units' => []];
                    }
                    if ($page === 'inventory' && in_array($role, ['owner', 'manager'], true)) {
                        try {
                            $globalInventoryCatalog = $client->rpc('list_global_inventory_catalog', $token, ['site' => $site]);
                        } catch (Throwable $ignored) {
                            $globalInventoryCatalog = [];
                        }
                    }
                }
                if ($canOps && $page === 'orders') {
                    try {
                        $printJobs = self::printJobs($client, $token, $site);
                    } catch (Throwable $ignored) {
                        $printJobs = [];
                    }
                }
                if ($canMedia && $page === 'media') {
                    try {
                        $mediaLibrary = $client->rpc('list_media_library', $token, [
                            'site' => $site,
                            'p_folder_id' => ($fid = trim((string) ($_GET['folder'] ?? ''))) !== '' ? $fid : null,
                            'p_query' => ($mq = trim((string) ($_GET['mq'] ?? ''))) !== '' ? $mq : null,
                            'p_kind' => ($mk = trim((string) ($_GET['kind'] ?? ''))) !== '' ? $mk : null,
                            'p_status' => ($mst = trim((string) ($_GET['mstatus'] ?? ''))) !== '' ? $mst : 'active',
                        ]);
                    } catch (Throwable $ignored) {
                        $mediaLibrary = ['folders' => [], 'assets' => []];
                    }
                    $socialPhotos = $client->rpc('list_media_photos', $token, ['site'=>$site]);
                    if ($mk === '' && in_array($mst, ['', 'active', 'all'], true)) {
                        $names = array_column($mediaLibrary['folders'], 'name', 'id');
                        foreach ($socialPhotos as $photo) {
                            $title = 'Ảnh ghép ' . substr($photo['id'], -8);
                            if ($mq !== '' && stripos($title, $mq) === false) continue;
                            foreach ($photo['placements'] as $placement) {
                                $folder = $placement['folder'];
                                if ($fid !== '' && $fid !== $folder) continue;
                                $folderPhotos[] = $placement + [
                                    'title'=>$title, 'id'=>$photo['id'], 'expires_at'=>$photo['expires_at'],
                                    'folder_name'=>$names[$folder] ?? 'Chưa phân thư mục',
                                ];
                            }
                        }
                    }
                    if (in_array($role, ['owner', 'manager'], true)) {
                        try {
                            $mediaCleanupJobs = $client->rpc('list_media_cleanup_jobs', $token, ['site' => $site]);
                        } catch (Throwable $ignored) {
                            $mediaCleanupJobs = [];
                        }
                    }
                }

                // Phase 4 customer photo support lookup.
                if ($canPhotoSupport && $page === 'photos') {
                    try {
                        $q = trim((string) ($_GET['q'] ?? ''));
                        $boothFilter = trim((string) ($_GET['booth'] ?? ''));
                        $dateFromRaw = trim((string) ($_GET['date_from'] ?? ''));
                        $dateToRaw = trim((string) ($_GET['date_to'] ?? ''));
                        $tz = new DateTimeZone('Asia/Ho_Chi_Minh');
                        $dateFrom = $dateFromRaw !== '' ? (new DateTimeImmutable($dateFromRaw, $tz))->format(DateTimeInterface::ATOM) : null;
                        $dateTo = $dateToRaw !== '' ? (new DateTimeImmutable($dateToRaw, $tz))->format(DateTimeInterface::ATOM) : null;
                        $selectedCollectionId = trim((string) ($_POST['collection_id'] ?? $_GET['collection'] ?? ''));

                        $collectionsSearch = $client->rpc('search_customer_collections', $token, [
                            'site' => $site,
                            'p_query' => $q !== '' ? $q : null,
                            'p_booth_id' => $boothFilter !== '' ? $boothFilter : null,
                            'p_date_from' => $dateFrom,
                            'p_date_to' => $dateTo,
                            'p_limit' => 30,
                            'p_offset' => 0,
                        ]);
                        if ($selectedCollectionId !== '') {
                            $collectionDetail = $client->rpc('get_customer_collection_detail', $token, [
                                'site' => $site,
                                'p_collection_id' => $selectedCollectionId,
                            ]);
                        }
                    } catch (Throwable $ignored) {
                        $collectionsSearch = ['items' => [], 'total' => 0];
                    }
                }

                try {
                    $filters = $client->select('camera_filters', [
                        'select' => 'code,badge_code,name,description,is_active',
                        'order' => 'display_order,code',
                    ], $token);
                    $packages = $client->select('packages', [
                        'select' => 'id,code,name,frame_code,description,price_vnd,included_copies,max_copies,extra_copy_price_vnd,is_active,display_order',
                        'order' => 'display_order,code',
                    ], $token);
                    $packagePrices = $client->select('package_prices', [
                        'select' => 'package_id,base_price_vnd,extra_copy_price_vnd,effective_from,effective_to,is_active',
                        'is_active' => 'eq.true',
                    ], $token);
                } catch (Throwable $ignored) {
                    $filters = [];
                    $packages = [];
                    $packagePrices = [];
                }
            }
        } catch (Throwable $error) {
            if (http_response_code() === 403 || $error->getCode() === 403) {
                http_response_code(403);
                $errorMessage = 'Bạn không có quyền thực hiện yêu cầu này.';
            } elseif (!$client) {
                http_response_code(503);
                $errorMessage = 'Máy chủ chưa được cấu hình Supabase.';
            } else {
                $errorMessage = self::friendlyError($error);
            }
            $message = $errorMessage;
        }

        require dirname(__DIR__) . '/views/access.php';
        return true;
    }

    private static function localTimestamp(string $value): string
    {
        $date = DateTimeImmutable::createFromFormat('!Y-m-d\TH:i', $value, new DateTimeZone('Asia/Ho_Chi_Minh'));
        if (!$date || $date->format('Y-m-d\TH:i') !== $value) {
            throw new InvalidArgumentException('Ngày giờ không hợp lệ.');
        }
        return $date->format(DATE_ATOM);
    }

    private static function printJobs(SupabaseClient $client, string $token, string $site): array
    {
        return $client->rpc('list_branch_print_jobs', $token, [
            'site' => $site,
            'p_status' => ($ps = trim((string) ($_GET['pstatus'] ?? ''))) !== '' ? $ps : null,
        ]);
    }

    private static function friendlyError(Throwable $error): string
    {
        if ($error instanceof InvalidArgumentException) {
            return $error->getMessage();
        }
        $msg = $error->getMessage();
        foreach ([
            'branch_unavailable' => 'Cơ sở đang bảo trì hoặc đóng cửa. Chủ cơ sở cần chuyển cơ sở sang Đang hoạt động trước khi mở máy.',
            'booth_has_blocking_incident' => 'Máy còn phiếu sự cố mức Cao hoặc Nghiêm trọng. Vào Sự cố & bảo trì để xử lý và đóng phiếu trước khi mở máy.',
            'unhealthy_critical_device' => 'Máy ảnh hoặc máy in của phòng vẫn đang Bảo trì hoặc Hỏng. Sau khi sửa, cập nhật trạng thái thiết bị trong bảng bên dưới rồi lưu kiểm tra máy lần nữa.',
            'missing_or_retired_critical_device' => 'Phòng cần ít nhất một máy ảnh và một máy in ở trạng thái Sẵn sàng. Kiểm tra cả hai thiết bị đã được gắn đúng phòng.',
            'booth_supplies_low' => 'Giấy hoặc mực dưới mức tối thiểu ghi trên thẻ máy. Nạp vật tư và nhập lượng thực tế rồi lưu kiểm tra lại.',
            'Shift overlap'=>'Nhân viên đã có ca trùng giờ.',
            'Open attendance'=>'Có ca đã vào nhưng chưa chấm ra.',
            'Outside shift'=>'Chỉ có thể vào ca trong thời gian được phân.',
            'Period still open'=>'Kỳ lương chưa kết thúc.',
            'Payroll overlap or frozen'=>'Kỳ lương bị trùng hoặc đã gửi duyệt.',
            'Split period'=>'Hãy tách kỳ tại ngày thay đổi chính sách.',
            'Return reason required'=>'Nhập lý do trả lại bảng lương.',
            'Invalid media folder'=>'Thư mục không thuộc cơ sở này hoặc không còn tồn tại.',
            'Social photo unavailable'=>'Ảnh đã hết hạn hoặc khách đã rút lại đồng ý.',
            'Revenue report changed'=>'Giao dịch đã thay đổi. Hãy kiểm tra số liệu mới và xác nhận lại trước khi chốt.',
            'Invalid interval'=>'Thời điểm kết thúc phải sau thời điểm bắt đầu.',
            'Discrepancy reason required'=>'Cần giải trình khi tổng tiền trên VNPay khác doanh thu đã chốt.',
            'Shift not assigned'=>'Hãy chọn đúng thời gian ca được phân công.',
            'Already reconciled'=>'Ca này đã được đối soát.',
            'Closing overlap'=>'Khoảng thời gian đã giao với một ca được chốt.',
            'Invalid closing interval'=>'Chỉ có thể chốt ca đã kết thúc.',
        ] as $code=>$hint) {
            if (str_contains($msg,$code)) return $hint;
        }
        if (str_contains($msg, 'insufficient_stock')) {
            return 'Không đủ số lượng tồn kho dùng được để xuất hoặc nạp máy.';
        }
        if (str_contains($msg, 'Duplicate active incident')) {
            return 'Đã tồn tại phiếu sự cố đang mở hoặc đang xử lý cho vấn đề này.';
        }
        if (str_contains($msg, 'ready conditions') || str_contains($msg, 'minimum requirement') || str_contains($msg, 'blocking active incidents') || str_contains($msg, 'Devices') || str_contains($msg, 'devices are not ready')) {
            return 'Máy chụp chưa đáp ứng đủ điều kiện Sẵn sàng (kiểm tra giấy/mực, thiết bị và sự cố liên quan).';
        }
        if (str_contains($msg, 'Resolution note is required')) {
            return 'Cần nhập kết quả kiểm tra/xử lý trước khi đóng phiếu sự cố.';
        }
        if (str_contains($msg, 'Incident is not open')) {
            return 'Phiếu sự cố này không còn ở trạng thái Chờ xử lý.';
        }
        if (str_contains($msg, 'must be claimed')) {
            return 'Cần tiếp nhận phiếu sự cố trước khi cập nhật hoặc đóng phiếu.';
        }
        if (str_contains($msg, 'invalid_print_issue')) {
            return 'Cần ghi lý do. Số bản đạt phải ít hơn số yêu cầu và tổng số bản đạt, hỏng không được vượt số yêu cầu.';
        }
        if (str_contains($msg, 'print_issue_locked')) {
            return 'Lệnh in đã được xử lý. Vui lòng kiểm tra lại lịch sử.';
        }
        if (str_contains($msg, 'invalid_reprint')) {
            return 'Cần chọn từ 1 đến 8 bản và ghi lý do in lại. Tải lại trang nếu yêu cầu đã được sử dụng.';
        }
        if (str_contains($msg, 'Valid stored final photo is required')) {
            return 'Chỉ có thể tạo lệnh in lại cho lượt chụp đã thanh toán có ảnh thành phẩm hợp lệ trên Storage.';
        }
        if (str_contains($msg, 'idempotency_key_conflict')) {
            return 'Mã idempotency_key đã được dùng cho một giao dịch kho khác nội dung tại cơ sở này.';
        }
        if (str_contains($msg, 'supply kind') || str_contains($msg, 'conversion ratio') || str_contains($msg, 'capacity limit') || str_contains($msg, 'at 100 percent')) {
            return 'Vật tư nạp máy không khớp loại giấy/mực, sai tỷ lệ quy đổi hoặc vượt giới hạn chứa của máy.';
        }
        if (str_contains($msg, 'delete_storage_failed')) {
            return 'Không thể xóa tệp trên Storage; tư liệu đã chuyển sang trạng thái Chờ xóa Storage để thử lại an toàn.';
        }
        if (str_contains($msg, 'upload_rollback_failed')) {
            return 'Lưu DB thất bại và hoàn tác Storage gặp lỗi; hệ thống đã ghi nhận vào hàng đợi dọn dẹp.';
        }
        if (str_contains($msg, 'pending deletion')) {
            return 'Tư liệu này đang ở trạng thái Chờ xóa Storage.';
        }
        return 'Yêu cầu chưa thành công. Kiểm tra lại dữ liệu nhập hoặc đăng nhập lại.';
    }

    private static function uuidV4(): string
    {
        $bytes = random_bytes(16);
        $bytes[6] = chr((ord($bytes[6]) & 0x0f) | 0x40);
        $bytes[8] = chr((ord($bytes[8]) & 0x3f) | 0x80);
        return vsprintf('%s%s-%s-%s-%s-%s%s%s', str_split(bin2hex($bytes), 4));
    }

    private static function nullIfEmpty(string $val): ?string
    {
        return $val === '' ? null : $val;
    }

    private static function saveTokens(array $response): void
    {
        if (empty($response['access_token']) || empty($response['refresh_token']) || empty($response['expires_in'])) {
            throw new RuntimeException('Invalid session');
        }
        $_SESSION['auth'] = [
            'access_token' => $response['access_token'],
            'refresh_token' => $response['refresh_token'],
            'expires_at' => time() + (int) $response['expires_in'],
        ];
    }
}
