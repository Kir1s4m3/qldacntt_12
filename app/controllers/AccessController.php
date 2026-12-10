<?php
declare(strict_types=1);

final class AccessController
{
    public static function handle(array $config, bool $admin, ?SupabaseClient $client = null): bool
    {
        $settings = $client ? [] : ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        if (($settings['PHOTORAIN_MODE'] ?? '') === 'demo'
            && in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1', '::1'], true)) {
            return false;
        }
        header('Cache-Control: no-store');
        header('Referrer-Policy: no-referrer');
        ini_set('session.use_strict_mode', '1');
        session_name('photorain_staff');
        $secure = isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off';
        session_set_cookie_params(['path' => rtrim(dirname($_SERVER['SCRIPT_NAME']), '/') . '/',
            'httponly' => true, 'secure' => $secure, 'samesite' => 'Lax']);
        session_start();
        $_SESSION['csrf'] ??= bin2hex(random_bytes(32));
        $message = '';
        $membership = null;
        $branches = [];
        $accounts = [];
        $sections = [];
        $roles = ['owner'=>'Chủ cửa hàng','manager'=>'Quản lý','staff'=>'Nhân viên trực ca',
            'technician'=>'Kỹ thuật viên','media'=>'Media'];
        $action = $_POST['action'] ?? '';
        try {
            if (!$secure && !in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1','::1'], true)) {
                throw new RuntimeException('HTTPS required');
            }
            $client ??= new SupabaseClient($settings['SUPABASE_URL'], $settings['SUPABASE_PUBLISHABLE_KEY']);
            if ($_SERVER['REQUEST_METHOD'] === 'POST' &&
                (!is_string($_POST['csrf'] ?? null) || !hash_equals($_SESSION['csrf'], $_POST['csrf']))) {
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
                $_SESSION = ['csrf'=>bin2hex(random_bytes(32))];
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
                $branches = $client->select('branches', ['select'=>'id,name','order'=>'name,id'], $token);
                $site = $_POST['branch'] ?? $_GET['branch'] ?? ($branches[0]['id'] ?? '');
                $assignments = $client->select('branch_memberships', ['select'=>'branch_id,role'], $token);
                foreach ($assignments as $row) {
                    if ($row['branch_id'] === $site && isset($roles[$row['role']])
                        && (!$admin || in_array($row['role'], ['owner','manager'], true))) {
                        $membership = $row;
                        break;
                    }
                }
                if (!$membership || (in_array($action, ['account','lock','unlock'], true)
                    && (!$admin || $membership['role'] !== 'owner'))) {
                    http_response_code(403);
                    throw new RuntimeException('Access denied');
                }
                if ($action === 'account') {
                    $client->account($token, ['site'=>$site, 'employee_email'=>(string) $_POST['email'],
                        'assigned_role'=>(string) $_POST['role'], 'disable'=>isset($_POST['locked'])]);
                    $message = 'Đã lưu phân quyền tại cơ sở.';
                }
                if ($admin && $membership['role'] === 'owner') {
                    if (in_array($action, ['lock','unlock'], true)) {
                        $client->lockEmployee($token, (string) $_POST['email'], $action === 'lock');
                        $message = 'Đã cập nhật trạng thái tài khoản.';
                    }
                    $accounts = $client->branchAccounts($token, $site);
                }
                $role = $membership['role'];
                $sections['Ca làm'] = array_column($client->select('staff_shifts', [
                    'select'=>'starts_at', 'branch_id'=>'eq.' . $site, 'order'=>'starts_at.desc', 'limit'=>20,
                ], $token), 'starts_at');
                if (in_array($role, ['owner','manager','media'], true)) {
                    $sections['Kho tư liệu'] = array_column($client->select('media_assets', [
                        'select'=>'name', 'branch_id'=>'eq.' . $site, 'order'=>'name,id', 'limit'=>20,
                    ], $token), 'name');
                }
                if (in_array($role, ['owner','manager','technician'], true)) {
                    $sections['Sự cố thiết bị'] = array_column($client->select('booth_incidents', [
                        'select'=>'summary,booths!inner(branch_id)', 'booths.branch_id'=>'eq.' . $site,
                        'order'=>'opened_at.desc', 'limit'=>20,
                    ], $token), 'summary');
                }
            }
        } catch (Throwable $error) {
            if (http_response_code() === 403) {
                $message = 'Bạn không có quyền thực hiện yêu cầu này.';
            } elseif (!$client) {
                http_response_code(503);
                $message = 'Máy chủ chưa được cấu hình Supabase.';
            } else {
                $message = 'Yêu cầu chưa thành công. Kiểm tra thông tin hoặc đăng nhập lại.';
            }
        }
        require dirname(__DIR__) . '/views/access.php';
        return true;
    }

    private static function saveTokens(array $response): void
    {
        if (empty($response['access_token']) || empty($response['refresh_token']) || empty($response['expires_in'])) {
            throw new RuntimeException('Invalid session');
        }
        $_SESSION['auth'] = ['access_token'=>$response['access_token'], 'refresh_token'=>$response['refresh_token'],
            'expires_at'=>time() + (int) $response['expires_in']];
    }
}
