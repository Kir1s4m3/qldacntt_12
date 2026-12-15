<?php
declare(strict_types=1);
// Only presentation settings belong in this array. Views can serialize it.
$config = require dirname(__DIR__) . '/config/config.php';
require_once dirname(__DIR__) . '/core/helpers.php';

spl_autoload_register(static function (string $class): void {
    $classes = [
        'AdminController' => 'controllers/AdminController.php',
        'GalleryController' => 'controllers/GalleryController.php',
        'GalleryApiController' => 'controllers/GalleryApiController.php',
        'KioskController' => 'controllers/KioskController.php',
        'StaffController' => 'controllers/StaffController.php',
        'AccessController' => 'controllers/AccessController.php',
        'KioskApiController' => 'controllers/KioskApiController.php',
        'PaymentController' => 'controllers/PaymentController.php',
        'PhotoSyncController' => 'controllers/PhotoSyncController.php',
        'MediaAssetController' => 'controllers/MediaAssetController.php',
        'DemoRepository' => 'models/DemoRepository.php',
        'PayrollCsv' => 'services/PayrollCsv.php',
        'ShiftSchedule' => 'models/ShiftSchedule.php',
        'SupabaseClient' => 'services/SupabaseClient.php',
        'SupabaseServiceClient' => 'services/SupabaseServiceClient.php',
        'SupabaseStorageClient' => 'services/SupabaseStorageClient.php',
        'ServerSettings' => 'services/ServerSettings.php',
        'VnpayService' => 'services/VnpayService.php',
        'KioskAuth' => 'services/KioskAuth.php',
        'PhotoValidator' => 'services/PhotoValidator.php',
        'MediaAssetValidator' => 'services/MediaAssetValidator.php',
    ];
    if (isset($classes[$class])) {
        require __DIR__ . '/' . $classes[$class];
    }
});
