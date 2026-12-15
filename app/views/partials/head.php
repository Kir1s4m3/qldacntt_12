<!doctype html>
<html lang="vi">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="theme-color" content="#8d2036">
    <title><?= e($title) ?> · <?= e($config['name']) ?></title>
    <link rel="icon" href="assets/images/favicon.svg" type="image/svg+xml">
    <?php foreach (['base', $stylesheet, 'interactions', 'interface-switcher', ...($extraStylesheets ?? [])] as $sheet):
        $cssPath = 'assets/css/' . $sheet . '.css';
        $cssVersion = filemtime(__DIR__ . '/../../../public/' . $cssPath);
    ?>
        <link rel="stylesheet" href="<?= e($cssPath) ?>?v=<?= $cssVersion ?>">
    <?php endforeach; ?>
</head>
<body class="<?= e($bodyClass ?? '') ?>">
