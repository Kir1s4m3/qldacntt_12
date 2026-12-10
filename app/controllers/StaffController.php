<?php
declare(strict_types=1);

final class StaffController
{
    public static function show(array $config): void
    {
        $demo = DemoRepository::dashboard();
        $employeeInterface = true;
        require dirname(__DIR__) . '/views/staff.php';
    }
}
