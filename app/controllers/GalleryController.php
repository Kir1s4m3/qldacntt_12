<?php
declare(strict_types=1);

final class GalleryController
{
    public static function show(
        array $config,
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?SupabaseStorageClient $storage = null
    ): void {
        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        $rawToken = trim((string) ($_GET['token'] ?? ''));
        $isDemo = (($settings['PHOTORAIN_MODE'] ?? '') === 'demo')
            && ServerSettings::isDirectLocalRequest()
            && $rawToken === '';

        if ($isDemo) {
            $galleryData = ['mode' => 'demo'];
            require dirname(__DIR__) . '/views/gallery.php';
            return;
        }

        header('Cache-Control: no-store');
        header('Referrer-Policy: no-referrer');

        $galleryData = [
            'mode' => 'auth',
            'state' => 'invalid',
            'message' => 'Đường dẫn nhận ảnh không hợp lệ hoặc thiếu mã truy cập.',
            'files' => [],
        ];

        if ($rawToken !== '' && KioskAuth::isValidRawToken($rawToken)) {
            try {
                $service ??= SupabaseServiceClient::fromEnvironment($settings);
                $storage ??= SupabaseStorageClient::fromEnvironment($settings);

                $resolved = $service->rpc('gallery_resolve_token', [
                    'p_token_hash' => KioskAuth::hashToken($rawToken),
                ]);
                $state = (string) ($resolved['state'] ?? 'invalid');

                if ($state === 'ready') {
                    $missingSlots = [];
                    $viewFiles = [];
                    foreach ((array) ($resolved['files'] ?? []) as $file) {
                        $objectPath = (string) ($file['object_path'] ?? '');
                        $slot = (string) ($file['slot'] ?? '');
                        $check = $objectPath !== ''
                            ? $storage->verifyObjectIntegrity(
                                $objectPath,
                                isset($file['mime_type']) ? (string) $file['mime_type'] : null,
                                isset($file['byte_size']) ? (int) $file['byte_size'] : null,
                                isset($file['sha256']) ? (string) $file['sha256'] : null,
                                true
                            )
                            : ['ok' => false, 'reason' => 'not_found'];
                        if (!$check['ok']) {
                            $missingSlots[] = $slot;
                            if (!empty($resolved['collection_id']) && $slot !== '') {
                                $service->rpc('kiosk_mark_media_missing', [
                                    'p_collection_id' => (string) $resolved['collection_id'],
                                    'p_slot' => $slot,
                                ]);
                            }
                            continue;
                        }
                        $viewFiles[] = [
                            'position' => (int) ($file['position'] ?? 0),
                            'slot' => $slot,
                            'mime_type' => (string) ($file['mime_type'] ?? 'image/jpeg'),
                            'byte_size' => (int) ($file['byte_size'] ?? 0),
                            'preview_url' => $storage->createSignedUrl($objectPath, 300),
                            'download_url' => 'api/gallery/download.php?token=' . rawurlencode($rawToken) . '&slot=' . rawurlencode($slot),
                        ];
                    }

                    if ($missingSlots !== []) {
                        $galleryData = [
                            'mode' => 'auth',
                            'state' => 'missing_storage',
                            'order_code' => $resolved['order_code'] ?? '',
                            'session_code' => $resolved['session_code'] ?? '',
                            'branch_name' => $resolved['branch_name'] ?? '',
                            'booth_name' => $resolved['booth_name'] ?? '',
                            'missing_slots' => $missingSlots,
                            'message' => 'Một số tệp ảnh hiện không tìm thấy trên kho lưu trữ. Vui lòng liên hệ nhân viên cơ sở để được hỗ trợ khôi phục.',
                            'files' => [],
                        ];
                    } else {
                        $galleryData = [
                            'mode' => 'auth',
                            'state' => 'ready',
                            'order_code' => $resolved['order_code'] ?? '',
                            'session_code' => $resolved['session_code'] ?? '',
                            'branch_name' => $resolved['branch_name'] ?? '',
                            'booth_name' => $resolved['booth_name'] ?? '',
                            'camera_name' => $resolved['camera_name'] ?? 'Classic',
                            'frame_name' => $resolved['frame_name'] ?? '',
                            'frame_color' => $resolved['frame_color'] ?? '#ffffff',
                            'caption' => $resolved['caption'] ?? '',
                            'capture_started_at' => $resolved['capture_started_at'] ?? ($resolved['issued_at'] ?? null),
                            'expires_at' => $resolved['expires_at'] ?? null,
                            'required_files' => (int) ($resolved['required_files'] ?? count($viewFiles)),
                            'files' => $viewFiles,
                        ];
                    }
                } else {
                    $galleryData = array_merge($resolved, [
                        'mode' => 'auth',
                        'state' => $state,
                        'files' => [],
                    ]);
                }
            } catch (Throwable $error) {
                $galleryData = [
                    'mode' => 'auth',
                    'state' => 'unavailable',
                    'message' => 'Chưa kết nối được dịch vụ lưu trữ ảnh lúc này. Vui lòng thử tải lại sau ít phút.',
                    'files' => [],
                ];
            }
        }

        require dirname(__DIR__) . '/views/gallery.php';
    }
}
