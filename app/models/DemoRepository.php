<?php
declare(strict_types=1);

final class DemoRepository
{
    public static function dashboard(): array
    {
        return require dirname(__DIR__) . '/data/demo.php';
    }
}
