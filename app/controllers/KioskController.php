<?php
declare(strict_types=1);

final class KioskController
{
    public static function show(array $config): void
    {
        require dirname(__DIR__) . '/views/kiosk.php';
    }
}
