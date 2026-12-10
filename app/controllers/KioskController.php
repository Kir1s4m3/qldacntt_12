<?php
declare(strict_types=1);

final class KioskController
{
    public static function show(array $config): void
    {
        $kioskSettings = array_intersect_key($config, array_flip([
            'booth', 'cameras', 'extra_copy_price', 'frames',
        ]));
        require dirname(__DIR__) . '/views/kiosk.php';
    }
}
