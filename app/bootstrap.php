<?php
declare(strict_types=1);
// Only presentation settings belong in this array. Views can serialize it.
$config = require dirname(__DIR__) . '/config/config.php';
require_once dirname(__DIR__) . '/core/helpers.php';

spl_autoload_register(static function (string $class): void {
    $classes = [
        'AdminController' => 'controllers/AdminController.php',
        'GalleryController' => 'controllers/GalleryController.php',
        'KioskController' => 'controllers/KioskController.php',
        'StaffController' => 'controllers/StaffController.php',
        'DemoRepository' => 'models/DemoRepository.php',
        'SupabaseClient' => 'services/SupabaseClient.php',
        'ServerSettings' => 'services/ServerSettings.php',
        'AccessController' => 'controllers/AccessController.php',
    ];
    if (isset($classes[$class])) {
        require __DIR__ . '/' . $classes[$class];
    }
});
