<?php
declare(strict_types=1);

final class KioskController
{
    public static function show(array $config): void
    {
        $settings = ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        $isDemo = (($settings['PHOTORAIN_MODE'] ?? '') === 'demo') && ServerSettings::isDirectLocalRequest();

        if ($isDemo) {
            $kioskSettings = array_intersect_key($config, array_flip([
                'booth', 'cameras', 'extra_copy_price', 'frames',
            ]));
            $kioskSettings['mode'] = 'demo';
            $kioskSettings['paired'] = true;
            $kioskSettings['ready'] = true;
            $kioskSettings['active_session'] = null;
            $branchLabel = $config['branch'];
            $boothLabel = $config['booth'];
            require dirname(__DIR__) . '/views/kiosk.php';
            return;
        }

        $kioskSettings = [
            'mode' => 'auth',
            'paired' => false,
            'ready' => false,
            'error' => '',
            'booth_info' => null,
            'active_session' => null,
            'booth' => 'Chưa ghép đôi máy chụp',
            'branch' => 'PhotoRain',
            'cameras' => [],
            'frames' => [],
            'extra_copy_price' => (int) ($config['extra_copy_price'] ?? 20000),
            'vnpay_configured' => VnpayService::fromSettings($settings)->isConfigured(),
        ];

        $rawToken = KioskAuth::readToken();
        if ($rawToken !== null) {
            try {
                $tokenHash = KioskAuth::hashToken($rawToken);
                $service = SupabaseServiceClient::fromEnvironment($settings);
                $catalog = $service->rpc('kiosk_get_catalog', [
                    'p_token_hash' => $tokenHash,
                ]);
                if (!empty($catalog['ok'])) {
                    $boothInfo = $catalog['booth'] ?? [];
                    $kioskSettings['paired'] = true;
                    $kioskSettings['booth_info'] = $boothInfo;
                    $kioskSettings['branch'] = (string) ($boothInfo['branch_name'] ?? 'PhotoRain');
                    $kioskSettings['booth'] = (string) ($boothInfo['booth_name'] ?? 'Kiosk');
                    $kioskSettings['ready'] = (($boothInfo['operational_status'] ?? '') === 'ready');
                    $kioskSettings['cameras'] = is_array($catalog['filters'] ?? null) ? $catalog['filters'] : [];
                    $kioskSettings['frames'] = is_array($catalog['packages'] ?? null) ? $catalog['packages'] : [];
                    if (!empty($kioskSettings['frames'][0]['extra_copy_price'])) {
                        $kioskSettings['extra_copy_price'] = (int) $kioskSettings['frames'][0]['extra_copy_price'];
                    }

                    if (!empty($boothInfo['has_active_session'])) {
                        $active = $service->rpc('kiosk_get_active_session', [
                            'p_token_hash' => $tokenHash,
                        ]);
                        if (!empty($active['has_active_session']) && !empty($active['progress']['ok'])) {
                            $kioskSettings['active_session'] = $active['progress'];
                        }
                    }
                } else {
                    $kioskSettings['error'] = 'Mã kích hoạt Kiosk không còn hiệu lực hoặc đã bị thu hồi.';
                }
            } catch (Throwable $error) {
                $kioskSettings['error'] = 'Không kết nối được máy chủ dịch vụ Supabase. Kiểm tra cấu hình máy chủ.';
            }
        }

        $branchLabel = $kioskSettings['branch'];
        $boothLabel = $kioskSettings['booth'];
        require dirname(__DIR__) . '/views/kiosk.php';
    }
}
