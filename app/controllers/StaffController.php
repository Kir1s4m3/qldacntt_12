<?php
declare(strict_types=1);

final class StaffController
{
    public static function show(array $config): void
    {
        if (AccessController::handle($config, false)) {
            return;
        }
        $demo = DemoRepository::dashboard();
        $employeeInterface = true;
        require dirname(__DIR__) . '/views/staff.php';
    }
}
