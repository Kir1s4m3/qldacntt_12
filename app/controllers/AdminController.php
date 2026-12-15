<?php
declare(strict_types=1);

final class AdminController
{
    public static function show(array $config): void
    {
        if (AccessController::handle($config, true)) {
            return;
        }
        $navigation = [
            'overview' => ['Tổng quan', 'home'],
            'media' => ['Ảnh & kho tư liệu', 'frame'],
            'equipment' => ['Phòng & máy chụp', 'camera'],
            'inventory' => ['Vật tư & phụ kiện', 'box'],
            'team' => ['Ca làm & tiền lương', 'users'],
            'reports' => ['Chốt ca & doanh thu', 'chart'],
            'accounts' => ['Tài khoản & phân quyền', 'shield'],
        ];
        $page = is_string($_GET['page'] ?? null) ? $_GET['page'] : 'overview';
        if (!isset($navigation[$page])) {
            http_response_code(404);
            $page = 'overview';
        }
        $demo = DemoRepository::dashboard();
        $shiftSlots = ShiftSchedule::SLOTS;
        require dirname(__DIR__) . '/views/admin.php';
    }
}
