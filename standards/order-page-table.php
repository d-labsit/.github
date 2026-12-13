<?php
/**
 * Renders the schema tables of standards/ORDER-PAGE.md from standards/order-page.json, so the human table and
 * the file CI reads are one truth.
 *
 *   php standards/order-page-table.php           print the generated block
 *   php standards/order-page-table.php --write   replace the block in ORDER-PAGE.md
 *   php standards/order-page-table.php --check   exit 1 when ORDER-PAGE.md differs (ci/test.sh)
 */

declare(strict_types=1);

const BEGIN_MARK = '<!-- BEGIN generated from order-page.json: php standards/order-page-table.php --write -->';
const END_MARK = '<!-- END generated from order-page.json -->';

$dir = __DIR__;
$schema = json_decode((string) file_get_contents("$dir/order-page.json"), true, 512, JSON_THROW_ON_ERROR);

$code = static fn (string $s): string => '`' . $s . '`';
$list = static fn (array $items): string => $items === [] ? '-' : implode(', ', array_map($code, $items));
$row = static fn (array $cells): string => '| ' . implode(' | ', $cells) . ' |';

$out = [BEGIN_MARK, '', '### Marketplaces', ''];
$out[] = $row(['Code', 'Name', 'Composer name', 'Status', 'Ships', 'Panel block', 'Actions', 'State guard']);
$out[] = $row(array_fill(0, 8, '---'));
foreach ($schema['marketplaces'] as $m) {
    $out[] = $row([
        $code($m['code']), $m['name'], $code($m['composer']), $m['status'], $m['ships'],
        $code($m['panel_block']), $list($m['actions']), $m['state_guard'] ? 'yes' : 'no',
    ]);
}
$out = array_merge($out, ['', '### Couriers', '']);
$out[] = $row(['Code', 'Name', 'Composer name', 'Blocks (display order)']);
$out[] = $row(array_fill(0, 4, '---'));
foreach ($schema['couriers'] as $c) {
    $out[] = $row([$code($c['code']), $c['name'], $code($c['composer']), $list($c['blocks'])]);
}
$out = array_merge($out, ['', '### Not couriers (carrier and order-page block, but no parcel booking)', '']);
$out[] = $row(['Composer name', 'Why not a courier']);
$out[] = $row(['---', '---']);
foreach ($schema['not_couriers'] as $n) {
    $out[] = $row([$code($n['composer']), $n['reason']]);
}

$panels = array_map(
    static fn (array $m): string => $m['panel_block'],
    array_filter($schema['marketplaces'], static fn (array $m): bool => $m['status'] === 'active')
);
sort($panels);
foreach ($schema['couriers'] as $c) {
    $panels = array_merge($panels, $c['blocks']);
}
$out = array_merge($out, [
    '',
    '### Left column of ' . $code($schema['order_view']['composer']) . ' (rule 4)',
    '',
    'The panel list, in this order (active marketplaces alphabetical, then the couriers):',
    '',
]);
foreach ($panels as $i => $panel) {
    $out[] = ($i + 1) . '. ' . $code($panel);
}
$out = array_merge($out, ['', END_MARK]);
$block = implode("\n", $out) . "\n";

$md = "$dir/ORDER-PAGE.md";
$mode = $argv[1] ?? '';
if ($mode === '') {
    echo $block;
    exit(0);
}
$text = (string) file_get_contents($md);
$start = strpos($text, BEGIN_MARK);
$end = strpos($text, END_MARK);
if ($start === false || $end === false || $end < $start) {
    fwrite(STDERR, "ORDER-PAGE.md: markers missing (" . BEGIN_MARK . " ... " . END_MARK . ")\n");
    exit(1);
}
$current = substr($text, $start, $end + strlen(END_MARK) + 1 - $start);
if ($mode === '--check') {
    if ($current === $block) {
        exit(0);
    }
    fwrite(STDERR, "standards/ORDER-PAGE.md: the schema table differs from order-page.json."
        . " Run: php standards/order-page-table.php --write\n");
    exit(1);
}
if ($mode === '--write') {
    file_put_contents($md, substr($text, 0, $start) . $block . substr($text, $end + strlen(END_MARK) + 1));
    exit(0);
}
fwrite(STDERR, "usage: php standards/order-page-table.php [--write|--check]\n");
exit(2);
