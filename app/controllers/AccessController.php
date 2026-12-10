<?php
declare(strict_types=1);

final class AccessController
{
    public static function handle(array $config, bool $admin, ?SupabaseClient $client = null): bool
    {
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
        $sections = [];
        $kiosks = [];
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
        $page = is_string($_GET['page'] ?? null) ? $_GET['page'] : (is_string($_POST['page'] ?? null) ? $_POST['page'] : 'overview');
        $allowedPages = ['overview', 'orders', 'photos', 'equipment', 'catalogue', 'accounts', 'operations'];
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
        $action = $_POST['action'] ?? '';
        $ownerOnlyActions = ['account', 'lock', 'unlock', 'update_package_price', 'set_photo_support'];
        $managerActions = ['booth_status', 'issue_kiosk_token', 'revoke_kiosk_token', 'release_booth_session'];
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
                header('Location: ' . ($admin ? 'admin.php' : 'staff.php'), true, 303);
                return true;
            }
            if ($action === 'login') {
                $auth = $client->password((string) $_POST['email'], (string) $_POST['password']);
                session_regenerate_id(true);
                $_SESSION = ['csrf' => bin2hex(random_bytes(32))];
                self::saveTokens($auth);
                header('Location: ' . ($admin ? 'admin.php' : 'staff.php'), true, 303);
                return true;
            }
            if (isset($_SESSION['auth'])) {
                $auth = $_SESSION['auth'];
                if ($auth['expires_at'] <= time() + 30) {
                    unset($_SESSION['auth']);
                    self::saveTokens($client->refresh($auth['refresh_token']));
                }
                $token = $_SESSION['auth']['access_token'];
                $branches = $client->select('branches', ['select' => 'id,name', 'order' => 'name,id'], $token);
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
                $canPhotoSupport = in_array($role, ['owner', 'manager'], true)
                    || ($role === 'staff' && !empty($membership['photo_support']));

                if (!$membership
                    || (in_array($action, $ownerOnlyActions, true) && (!$admin || $role !== 'owner'))
                    || (in_array($action, $managerActions, true) && (!$admin || !in_array($role, ['owner', 'manager'], true)))
                    || (in_array($action, $photoSupportActions, true) && !$canPhotoSupport)
                    || ($page === 'photos' && !$canPhotoSupport)) {
                    http_response_code(403);
                    throw new RuntimeException('Access denied');
                }

                // Phase 2 owner actions.
                if ($action === 'account') {
                    $client->account($token, [
                        'site' => $site,
                        'employee_email' => (string) $_POST['email'],
                        'assigned_role' => (string) $_POST['role'],
                        'disable' => isset($_POST['locked']),
                    ]);
                    $message = 'Đã lưu phân quyền tại cơ sở.';
                }
                if ($admin && $role === 'owner' && in_array($action, ['lock', 'unlock'], true)) {
                    $client->lockEmployee($token, (string) $_POST['email'], $action === 'lock');
                    $message = 'Đã cập nhật trạng thái tài khoản.';
                }
                if ($action === 'set_photo_support') {
                    $client->rpc('set_photo_support', $token, [
                        'site' => $site,
                        'employee_email' => (string) ($_POST['email'] ?? ''),
                        'enabled' => (($_POST['enabled'] ?? '0') === '1'),
                    ]);
                    $message = 'Đã cập nhật quyền hỗ trợ ảnh khách (UC03).';
                }

                // Phase 3 management actions.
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

                // Phase 4 photo support actions.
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
                    $reissuedGalleryUrl = ServerSettings::publicBaseUrl($settings) . '/gallery.php?token=' . $rawGalleryToken;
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
                            $storage = SupabaseStorageClient::fromEnvironment($settings);
                            $service = SupabaseServiceClient::fromEnvironment($settings);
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

                if ($admin && $role === 'owner') {
                    try {
                        $accounts = $client->rpc('branch_accounts_with_support', $token, ['site' => $site]);
                    } catch (Throwable $ignored) {
                        $accounts = $client->branchAccounts($token, $site);
                    }
                }

                // Phase 2 operational sections (kept compatible with FixtureClient).
                $sections['Ca làm'] = array_column($client->select('staff_shifts', [
                    'select' => 'starts_at',
                    'branch_id' => 'eq.' . $site,
                    'order' => 'starts_at.desc',
                    'limit' => 20,
                ], $token), 'starts_at');
                if (in_array($role, ['owner', 'manager', 'media'], true)) {
                    $sections['Kho tư liệu'] = array_column($client->select('media_assets', [
                        'select' => 'name',
                        'branch_id' => 'eq.' . $site,
                        'order' => 'name,id',
                        'limit' => 20,
                    ], $token), 'name');
                }
                if (in_array($role, ['owner', 'manager', 'technician'], true)) {
                    $sections['Sự cố thiết bị'] = array_column($client->select('booth_incidents', [
                        'select' => 'summary,booths!inner(branch_id)',
                        'booths.branch_id' => 'eq.' . $site,
                        'order' => 'opened_at.desc',
                        'limit' => 20,
                    ], $token), 'summary');
                }

                // Phase 3 live queries (graceful degradation on Phase 2 mock fixtures).
                if (in_array($role, ['owner', 'manager', 'staff'], true)) {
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
                            'select' => 'code,order_id,booth_id,status,issued_at,capture_started_at,completed_at',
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
            if (http_response_code() === 403) {
                $errorMessage = 'Bạn không có quyền thực hiện yêu cầu này.';
            } elseif (!$client) {
                http_response_code(503);
                $errorMessage = 'Máy chủ chưa được cấu hình Supabase.';
            } else {
                $errorMessage = 'Yêu cầu chưa thành công. Kiểm tra thông tin hoặc đăng nhập lại.';
            }
            $message = $errorMessage;
        }
        require dirname(__DIR__) . '/views/access.php';
        return true;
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
