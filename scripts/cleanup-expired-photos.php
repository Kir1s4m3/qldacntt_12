<?php
declare(strict_types=1);

/**
 * CLI-only cleanup job for expired customer photo collections (> 7 days).
 * Defaults to --dry-run. Pass --execute to actually delete expired Storage objects.
 */
if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit('CLI only.');
}

require dirname(__DIR__) . '/app/bootstrap.php';

function runExpiredPhotoCleanup(
    array $argv,
    ?array $settings = null,
    ?SupabaseServiceClient $service = null,
    ?SupabaseStorageClient $storage = null
): int {
    $execute = in_array('--execute', $argv, true);
    $limit = 50;
    foreach ($argv as $arg) {
        if (str_starts_with($arg, '--limit=')) {
            $limit = max(1, min((int) substr($arg, 8), 200));
        }
    }

    $settings ??= ServerSettings::load(dirname(__DIR__) . '/.env');
    $service ??= SupabaseServiceClient::fromEnvironment($settings);
    $storage ??= SupabaseStorageClient::fromEnvironment($settings);

    $collections = $service->rpc('cleanup_list_expired_collections', ['p_limit' => $limit]);
    $count = count($collections);
    echo ($execute ? '[EXECUTE]' : '[DRY-RUN]') . " Expired collections found: {$count}\n";

    foreach ($collections as $item) {
        $colId = (string) ($item['collection_id'] ?? '');
        $sessionCode = (string) ($item['session_code'] ?? '');
        $paths = is_array($item['object_paths'] ?? null) ? $item['object_paths'] : [];
        echo " - {$colId} (session {$sessionCode}, files=" . count($paths) . ", expires_at=" . ($item['expires_at'] ?? '') . ")\n";

        if ($execute && $colId !== '') {
            if ($paths !== []) {
                $storage->deleteObjects($paths);
            }
            $service->rpc('cleanup_mark_collection_cleaned', ['p_collection_id' => $colId]);
            echo "   cleaned.\n";
        }
    }
    return 0;
}

if (realpath($_SERVER['SCRIPT_FILENAME'] ?? '') === __FILE__) {
    exit(runExpiredPhotoCleanup($argv));
}
