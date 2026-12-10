<?php
declare(strict_types=1);

// Mirror the public page routes for the PHP development server.
$path = explode('?', $_SERVER['REQUEST_URI'], 2)[0];
if (preg_match('~^/(index|admin|staff|gallery|payment-return|api/(?:gallery|media)/download)(\.php)?$~D', $path, $match)) {
    if (isset($match[2]) || $path === '/index') {
        $target = $match[1] === 'index' ? '/' : '/' . $match[1];
        $query = $_SERVER['QUERY_STRING'] ?? '';
        header('Location: ' . $target . ($query === '' ? '' : '?' . $query), true, 308);
        return true;
    }
    $_SERVER['SCRIPT_NAME'] = $path . '.php';
    require dirname(__DIR__) . '/public' . $_SERVER['SCRIPT_NAME'];
    return true;
}
return false;
