#!/usr/bin/env bash
# Quality gate shared by every d-labsit Magento module. CI runs it on each pull
# request (.github/workflows/module-ci.yml); developers and AI agents run the
# same script locally before opening one:
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/d-labsit/.github/main/ci/check.sh)
#
# Run it from the module root inside a Magento dev container (PHP 8.4+,
# composer, xmllint, phpcs with the Magento2 standard). phpstan/phpunit run
# through the module's own dev/ci/run.sh, or else through ci/module-run.sh when
# the module ships composer.ci.json.
#
# Convention checks (marked "soft" below) only warn for now, so no module goes
# red before it is fixed; DLABSIT_CI_STRICT=1 makes them fail the gate.
set -uo pipefail

RAW_BASE=https://raw.githubusercontent.com/d-labsit/.github/main
CANONICAL_AGENTS_URL=$RAW_BASE/AGENTS.md
BEGIN_MARK='<!-- BEGIN d-labsit shared rules -->'
END_MARK='<!-- END d-labsit shared rules -->'
# Empty when the script comes through a pipe (curl ... | bash): no files next to it.
SCRIPT_DIR=$([ -n "${BASH_SOURCE[0]:-}" ] && cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)

failed=()
warned=()
in_ci() { [ -n "${GITHUB_ACTIONS:-}" ]; }
group() { if in_ci; then echo "::group::$1"; else echo "== $1"; fi; }
endgroup() { if in_ci; then echo "::endgroup::"; fi; }
run() {
    local name=$1; shift
    group "$name"
    if "$@"; then echo "ok"; else failed+=("$name"); in_ci && echo "::error::$name failed"; fi
    endgroup
}
# Like run, but a failure is a warning unless DLABSIT_CI_STRICT=1.
soft() {
    local name=$1; shift
    if [ "${DLABSIT_CI_STRICT:-0}" = 1 ]; then run "$name" "$@"; return; fi
    group "$name"
    local out
    if out=$("$@" 2>&1); then echo "ok"; endgroup; return; fi
    echo "$out"
    endgroup
    warned+=("$name")
    if in_ci; then
        out=${out//'%'/%25}; out=${out//$'\r'/%0D}; out=${out//$'\n'/%0A}
        echo "::warning title=$name::$out"
    fi
}

# Tracked files only: vendor/, generated output and the CI checkout of this
# repo (.module-ci) never count.
files() { git ls-files -- "$@" 2>/dev/null; }

check_composer() {
    composer validate --no-check-lock --no-check-publish --no-interaction
}

check_php_lint() {
    local out
    out=$(files '*.php' '*.phtml' | xargs -r -n1 -P4 php -l 2>&1 | grep -v '^No syntax errors detected')
    [ -z "$out" ] || { echo "$out"; return 1; }
}

check_phpcs() {
    local phpcs
    phpcs=$(command -v phpcs || echo vendor/bin/phpcs)
    [ -x "$phpcs" ] || { echo "phpcs not found (install magento/magento-coding-standard)"; return 1; }
    local list
    list=$(files '*.php' '*.phtml' | grep -v -e '^dev/' -e '^Test/Unit/_files/')
    [ -n "$list" ] || return 0
    # Errors only (-n); warnings are advice, not a gate. testVersion follows the
    # PHP 8.4 baseline, otherwise PHPCompatibility flags 8.2+ syntax.
    echo "$list" | xargs "$phpcs" --standard=Magento2 -n -q --extensions=php,phtml --runtime-set testVersion 8.4-
}

# Substantive Magento2 warnings (severity 7 and up: escaping, discouraged
# functions, empty catch blocks, performance). The lower ones (docblocks, line
# length) stay advice: typed code and phpstan level 6 cover what they ask for.
check_phpcs_warnings() {
    local phpcs list
    phpcs=$(command -v phpcs || echo vendor/bin/phpcs)
    [ -x "$phpcs" ] || return 0
    list=$(files '*.php' '*.phtml' | grep -v -e '^dev/' -e '^Test/')
    [ -n "$list" ] || return 0
    echo "$list" | xargs "$phpcs" --standard=Magento2 --error-severity=0 --warning-severity=7 -q \
        --extensions=php,phtml --runtime-set testVersion 8.4- --runtime-set ignore_warnings_on_exit 0
}


# 9.4/9.10: session and cookie state in cacheable code ends up in the
# full-page cache and is served to the next visitor. The request is fine: the
# URL is part of the cache key. Controllers and plugins on controllers may use
# session and cookies.
check_session_in_cacheable_code() {
    local out
    out=$(src_php | grep -E '^(Block|ViewModel|Model|Plugin|Observer|Helper)/' | grep -v '^Plugin/Controller/' \
        | xargs -r grep -HnE '^\s*(private|protected|public)?\s*(readonly\s+)?\\?([A-Za-z\\]*\\)?(SessionManagerInterface|Session|CookieManagerInterface)\s+\$' \
        | grep -vE 'adobe-tg: ' )
    [ -z "$out" ] || { echo "$out"; echo "session/cookie injected in code that can render into a cached page: one visitor's state can be served to the next (Adobe TG 9.4, 9.10). Move it to a controller, a CustomerData section or JS; or put '// adobe-tg: <why this never renders into a cached page>' on that line"; return 1; }
}

# 4.x + extension best practices: around plugins cost a stack frame on every
# call and hide the original; before/after plugins are the default.
check_around_plugins() {
    local out
    out=$(src_php | grep '^Plugin/' | xargs -r grep -HnE -B2 'public function around[A-Z]' \
        | awk '/adobe-tg: /{skip=1} /public function around[A-Z]/{ if (!skip) print; skip=0 } /^--$/{skip=0}')
    [ -z "$out" ] || { echo "$out"; echo "around plugin without a reason: use a before/after plugin, or put '// adobe-tg: <why around is needed>' on the line above"; return 1; }
}

# Extension best practices: no Helper catch-all classes; put the code in the
# class it belongs to (service, view model, value object).
check_helper_classes() {
    local out
    out=$(src_php | grep -E '(^|/)Helper/[^/]+\.php$' | xargs -r grep -L 'adobe-tg: ')
    [ -z "$out" ] || { echo "$out"; echo "Helper classes: move the code to a service, view model or the class it operates on (Adobe extension best practices). An existing helper that stays gets '// adobe-tg: legacy helper, no new methods' at the class"; return 1; }
}

# 15.7.2: data changes only through POST. A GET action that saves or deletes is
# reachable by a link or an image tag (CSRF).
check_get_actions_change_data() {
    local f out=""
    for f in $(src_php | grep '^Controller/'); do
        grep -q 'HttpGetActionInterface' "$f" || continue
        grep -q 'HttpPostActionInterface' "$f" && continue
        grep -q 'adobe-tg: ' "$f" && continue
        grep -qE '\->(save|delete|deleteById)\(' "$f" && out+="$f"$'\n'
    done
    [ -z "$out" ] || { echo "$out"; echo "GET action that saves or deletes: data changes go through POST (Adobe TG 15.7.2), or put '// adobe-tg: <why GET is safe here>' at the class"; return 1; }
}

check_xml() {
    local rc=0 f
    while IFS= read -r f; do
        xmllint --noout "$f" || rc=1
    done < <(files '*.xml' '*.xsd')
    return $rc
}

# Magento's validate-zero-or-greater and its sisters accept "2,50", which PHP
# reads as 2: the customer pays the wrong amount and nobody sees why.
# validate-number (or -digits) next to it refuses the comma.
check_decimal_comma() {
    local out
    out=$(files '*etc/adminhtml/system.xml' | xargs -r grep -nHE '<validate>.*validate-(zero-or-greater|greater-than-zero|not-negative-number)' \
        | grep -vE 'validate-(number|digits)([^-a-z]|$)')
    [ -z "$out" ] || { echo "$out"; echo "Amount field that accepts a decimal comma (\"2,50\" is read as 2): add validate-number"; return 1; }
}

# Every locale CSV must parse, hold no duplicate phrases, and translate the same
# set of phrases as the other locales: a phrase added to one file and not the
# others shows up untranslated in those store views. en_US.csv may hold a subset
# (an untranslated phrase already renders in English).
check_i18n() {
    [ -d i18n ] || { echo "no i18n/ directory"; return 0; }
    php <<'PHP'
<?php
$files = glob('i18n/*.csv');
if (!$files) { echo "i18n/ has no CSV files\n"; exit(0); }
$keys = []; $bad = false;
foreach ($files as $file) {
    $locale = basename($file, '.csv');
    $fh = fopen($file, 'r'); $line = 0; $seen = [];
    while (($row = fgetcsv($fh, null, ',', '"', '')) !== false) {
        $line++;
        if ($row === [null]) { continue; }
        if (count($row) < 2) { echo "$file:$line: needs \"phrase\",\"translation\"\n"; $bad = true; continue; }
        if (isset($seen[$row[0]])) { echo "$file:$line: duplicate phrase \"{$row[0]}\"\n"; $bad = true; }
        $seen[$row[0]] = true;
    }
    fclose($fh);
    $keys[$locale] = $seen;
}
$all = [];
foreach ($keys as $locale => $set) { if ($locale !== 'en_US') { $all += $set; } }
foreach ($keys as $locale => $set) {
    if ($locale === 'en_US') { continue; }
    foreach (array_diff_key($all, $set) as $phrase => $_) {
        echo "i18n/$locale.csv: missing \"$phrase\"\n"; $bad = true;
    }
}
exit($bad ? 1 : 0);
PHP
}

# AGENTS.md carries the shared rules between two markers, copied verbatim from
# d-labsit/.github; CLAUDE.md imports it. A stale copy means an agent works
# from old rules, so drift fails the gate.
check_agents() {
    [ -f AGENTS.md ] || { echo "AGENTS.md missing"; return 1; }
    grep -qx '@AGENTS.md' CLAUDE.md 2>/dev/null || { echo "CLAUDE.md must contain the line @AGENTS.md"; return 1; }
    local canonical
    if [ -n "${MODULE_CI_DIR:-}" ] && [ -f "$MODULE_CI_DIR/AGENTS.md" ]; then
        canonical=$(cat "$MODULE_CI_DIR/AGENTS.md")
    else
        canonical=$(curl -fsSL "$CANONICAL_AGENTS_URL") || { echo "cannot fetch $CANONICAL_AGENTS_URL"; return 1; }
    fi
    local block='/^'"$BEGIN_MARK"'$/,/^'"$END_MARK"'$/p'
    if ! diff <(echo "$canonical" | sed -n "$block") <(sed -n "$block" AGENTS.md); then
        echo "AGENTS.md shared block differs from d-labsit/.github (diff above: < canonical, > this repo)"
        return 1
    fi
}

# --- Convention checks (soft) -------------------------------------------------

# Non-test PHP: Test/ and dev/ may do what production code must not.
src_php() { files '*.php' '*.phtml' | grep -v -e '^Test/' -e '^dev/'; }
# composer.json field via PHP (always present: composer needs it).
composer_get() {
    php -r '$j = json_decode((string) @file_get_contents(getenv("COMPOSER_JSON") ?: "composer.json"), true);
        $v = $j; foreach (array_slice($argv, 1) as $k) { $v = is_array($v) ? ($v[$k] ?? null) : null; }
        if (is_string($v)) { echo $v; }' -- "$@"
}
# A package can hold several modules in sub-directories (magento2-ga4-datalayer:
# DataLayer/, TagManager/). Module-level checks run once per module directory,
# with the package's composer.json.
module_dirs() {
    if [ -f registration.php ]; then echo .; return; fi
    files '*/registration.php' | xargs -r -n1 dirname | grep -v -e '^dev' -e '^Test' | sort -u
}
per_module() {
    local fn=$1 d rc=0 root=$PWD
    for d in $(module_dirs); do
        (cd "$d" && COMPOSER_JSON="$root/composer.json" "$fn") || rc=1
    done
    return $rc
}

is_core() { [ "$(composer_get name)" = dlabsit/module-core ]; }
needs_core() { [ -n "$(composer_get require dlabsit/module-core)" ]; }

# Without the whitelist Magento refuses to drop or rename columns and indexes later.
check_db_whitelist() {
    [ -z "$(files etc/db_schema.xml)" ] || [ -f etc/db_schema_whitelist.json ] \
        || { echo "etc/db_schema.xml without etc/db_schema_whitelist.json (bin/magento setup:db-declaration:generate-whitelist)"; return 1; }
}

# The git tag vX.Y.Z is the version; a "version" field is a second truth that drifts.
check_composer_version() {
    [ -z "$(composer_get version)" ] || { echo "composer.json has \"version\": remove it, the tag vX.Y.Z is the version"; return 1; }
}

# '*' or '>=' without an upper bound lets a breaking Core 2.0 in.
check_core_constraint() {
    local c
    c=$(composer_get require dlabsit/module-core)
    [ -n "$c" ] || return 0
    if [ "$c" = '*' ] || { [[ $c == *'>='* ]] && [[ $c != *'<'* ]]; }; then
        echo "dlabsit/module-core constraint \"$c\" has no upper bound: use ^1.2"; return 1
    fi
}

# Core defines the one dlabsit tab; modules put their sections in it.
check_config_tab() {
    is_core && return 0
    local out
    out=$(files 'etc/adminhtml/system.xml' | xargs -r grep -HnE '<tab[[:space:]]+id=' | grep -v 'id="dlabsit"')
    [ -z "$out" ] || { echo "$out"; echo "own <tab id=...> in system.xml: use <tab>dlabsit</tab> from Dlabsit_Core"; return 1; }
}

# A module with admin config that depends on Core gets an entry under Core's
# Dlabsit menu. Modules without system.xml or without Core are skipped.
check_menu() {
    is_core && return 0
    [ -n "$(files etc/adminhtml/system.xml)" ] && needs_core || return 0
    grep -qs 'parent="Dlabsit_Core::dlabsit"' etc/adminhtml/menu.xml \
        || { echo "admin config without a menu item under Dlabsit_Core::dlabsit (etc/adminhtml/menu.xml)"; return 1; }
    grep -qsE 'id="Dlabsit_[A-Za-z0-9]+::dlabsit_menu"' etc/adminhtml/menu.xml \
        || { echo "no menu heading Dlabsit_<Name>::dlabsit_menu with the module's pages and Configuration under it (see AGENTS.md, Admin menu)"; return 1; }
}

# ACL standard (AGENTS.md, ACL): Magento_Backend::admin > Dlabsit_Core::dlabsit
# (title only in Core) > one module root (= the menu heading's resource) >
# a child per page and one for the config section. Every own resource a
# controller, menu item, config section, grid or layout block uses exists here.
check_acl() {
    is_core && return 0
    php <<'PHP'
<?php
$fail = [];
$ls = static fn (string $glob): array => array_filter(explode("\n", (string) shell_exec('git ls-files -- ' . escapeshellarg($glob) . ' 2>/dev/null')));
$xml = static function (string $f) use (&$fail): ?SimpleXMLElement {
    $x = @simplexml_load_file($f);
    if ($x === false) { $fail[] = "$f: not parseable"; return null; }
    return $x;
};
$module = is_file('etc/module.xml') ? (string) ($xml('etc/module.xml')?->module['name'] ?? '') : '';
if (!str_starts_with($module, 'Dlabsit_')) { exit(0); }
$own = $module . '::';
$controllers = array_filter($ls('Controller/Adminhtml/*'), static fn ($f) => str_ends_with($f, '.php'));
$hasAdmin = $controllers || is_file('etc/adminhtml/system.xml') || is_file('etc/adminhtml/menu.xml');
if (!is_file('etc/acl.xml')) {
    if ($hasAdmin) { echo "admin pages or config without etc/acl.xml\n"; exit(1); }
    exit(0);
}
$acl = $xml('etc/acl.xml');
$defined = [];
$root = null;
if ($acl) {
    foreach ($acl->xpath('//resource') as $r) {
        $id = (string) $r['id'];
        if ($id === 'Dlabsit_Core::dlabsit' && (isset($r['title']) || isset($r['sortOrder']))) {
            $fail[] = 'etc/acl.xml: Dlabsit_Core::dlabsit has a title/sortOrder; only Dlabsit_Core defines them (reference it by id)';
        }
        if (!str_starts_with($id, $own)) { continue; }
        $defined[$id] = true;
        if ((string) $r['title'] === '' || (string) $r['translate'] !== 'title') {
            $fail[] = "etc/acl.xml: $id needs a title and translate=\"title\"";
        }
    }
    $roots = $acl->xpath("//resource[@id='Magento_Backend::admin']/resource[@id='Dlabsit_Core::dlabsit']/resource[starts-with(@id,'$own')]");
    if (count($roots) !== 1) {
        $fail[] = 'etc/acl.xml: needs exactly one module root ' . $own . '<name> directly under Dlabsit_Core::dlabsit (found ' . count($roots) . ')';
    } else {
        $root = (string) $roots[0]['id'];
        $inRoot = count($roots[0]->xpath('descendant-or-self::resource'));
        if ($inRoot !== count($defined)) {
            $fail[] = "etc/acl.xml: every $own* resource sits under the module root $root";
        }
    }
}
$check = static function (string $where, string $res) use (&$fail, $defined, $own): void {
    if (str_starts_with($res, $own) && !isset($defined[$res])) { $fail[] = "$where: $res is not in etc/acl.xml"; }
};
if (is_file('etc/adminhtml/system.xml') && ($sys = $xml('etc/adminhtml/system.xml'))) {
    foreach ($sys->xpath('//section') as $s) {
        if (trim((string) $s->tab) !== 'dlabsit') { continue; }
        $res = trim((string) $s->resource);
        if (!str_starts_with($res, $own)) {
            $fail[] = "etc/adminhtml/system.xml: section {$s['id']} needs its own resource ($own" . 'config), not "' . $res . '"';
        }
        $check("section {$s['id']}", $res);
    }
}
if (is_file('etc/adminhtml/menu.xml') && ($menu = $xml('etc/adminhtml/menu.xml'))) {
    foreach ($menu->xpath('//add') as $a) {
        $check("menu {$a['id']}", (string) $a['resource']);
        if (str_ends_with((string) $a['id'], '::dlabsit_menu') && $root !== null && (string) $a['resource'] !== $root) {
            $fail[] = "etc/adminhtml/menu.xml: heading {$a['id']} uses resource \"{$a['resource']}\"; it uses the module root $root, so every role with one of the module's rights sees it";
        }
    }
}
foreach ($controllers as $f) {
    $src = (string) file_get_contents($f);
    if (preg_match_all("/ADMIN_RESOURCE\s*=\s*['\"]([^'\"]+)/", $src, $m)) {
        foreach ($m[1] as $res) { $check($f, $res); }
    } elseif (!preg_match('/^\s*abstract\s+class/m', $src)
        && preg_match('/\bextends\s+(?:\S*Backend.App.)?Action\b/', $src)) {
        $fail[] = "$f: admin controller without ADMIN_RESOURCE (it falls back to Magento_Backend::admin: every admin user may run it)";
    }
}
foreach (array_merge($ls('view/adminhtml/ui_component/*.xml'), $ls('view/adminhtml/layout/*.xml')) as $f) {
    preg_match_all('/(?:<aclResource>|aclResource=")\s*([A-Za-z0-9_]+::[A-Za-z0-9_]+)/', (string) file_get_contents($f), $m);
    foreach ($m[1] as $res) { $check($f, $res); }
}
if ($fail) { echo implode("\n", array_unique($fail)), "\n(see AGENTS.md, ACL)\n"; exit(1); }
PHP
}

# The Core dashboard is the module list; its entry must match the module.
check_module_info() {
    is_core && return 0
    needs_core || return 0
    local di name section reg heading
    di=$(cat etc/di.xml etc/adminhtml/di.xml 2>/dev/null | tr '\n' ' ')
    [[ $di == *'Dlabsit\Core\Model\ModuleRegistry'* ]] \
        || { echo "not registered with Dlabsit\\Core\\Model\\ModuleRegistry in etc/di.xml: the module is missing from the dashboard"; return 1; }
    name=$(composer_get name)
    grep -qE "name=\"composer_name\"[^>]*>[[:space:]]*${name}[[:space:]]*<" <<<"$di" \
        || { echo "ModuleRegistry entry: composer_name is not \"$name\""; return 1; }
    reg=$(sed 's/.*Dlabsit\\Core\\Model\\ModuleRegistry//' <<<"$di" | grep -oE '<item name="name"[^>]*>[^<]*' | head -1 | sed -E 's/.*>[[:space:]]*//; s/[[:space:]]*$//')
    heading=$(tr '\n' ' ' < etc/adminhtml/menu.xml 2>/dev/null | grep -oE '<add id="Dlabsit_[A-Za-z0-9]+::dlabsit_menu"[^>]*' | grep -oE 'title="[^"]*"' | head -1 | sed -E 's/title="(.*)"/\1/')
    [ -z "$heading" ] || [ "$reg" = "$heading" ] \
        || { echo "ModuleRegistry name \"$reg\" differs from the menu heading \"$heading\": use the product name in both"; return 1; }
    ! grep -q 'name="version"' <<<"$di" \
        || { echo "ModuleRegistry entry has \"version\": remove it, Core reads the installed version from Composer"; return 1; }
    section=$(grep -oE 'name="config_section"[^>]*>[[:space:]]*[a-z0-9_]+' <<<"$di" | sed -E 's/.*>[[:space:]]*//')
    [ -z "$section" ] || grep -qs "<section id=\"$section\"" etc/adminhtml/system.xml \
        || { echo "ModuleRegistry config_section \"$section\" is not a <section> in etc/adminhtml/system.xml"; return 1; }
    [ -z "$section" ] || sed -n '/<group id="dlabsit_info"/,/<\/group>/p' etc/adminhtml/system.xml | tr '\n' ' ' \
        | grep -q 'type="expanded">1<.*InfoBanner</frontend_model>' \
        || { echo "section \"$section\" has no open Module Info group at the top: add <group id=\"dlabsit_info\" sortOrder=\"1\"> with <attribute type=\"expanded\">1</attribute> and the Core InfoBanner (magento2-core README)"; return 1; }
}

check_object_manager() {
    local out
    out=$(src_php | xargs -r grep -Hn 'ObjectManager::getInstance')
    [ -z "$out" ] || { echo "$out"; echo "ObjectManager::getInstance() outside Test/: use constructor injection"; return 1; }
}

# Level 6 is the org minimum; errors from before live in phpstan-baseline.neon.
check_phpstan_level() {
    [ "$(composer_get type)" = magento2-language ] && return 0
    [ -n "$(src_php)" ] || return 0
    local conf lvl
    conf=$(files phpstan.neon phpstan.neon.dist phpstan.dist.neon | head -1)
    [ -n "$conf" ] || { echo "no phpstan config: add phpstan.neon with level: 6 and composer.ci.json (see AGENTS.md)"; return 1; }
    lvl=$(grep -oE '^[[:space:]]*level:[[:space:]]*[0-9a-z]+' "$conf" | head -1 | sed -E 's/.*:[[:space:]]*//')
    [ "$lvl" = max ] || [ "${lvl:-0}" -ge 6 ] 2>/dev/null \
        || { echo "$conf: phpstan level ${lvl:-unset}, the minimum is 6 (existing errors go in phpstan-baseline.neon)"; return 1; }
}

# Declarative schema and patches made setup_version obsolete.
check_setup_version() {
    ! grep -qs 'setup_version' etc/module.xml || { echo "etc/module.xml has setup_version: remove it"; return 1; }
}

# check_i18n compares locales; this makes sure there is something to compare.
check_i18n_locale() {
    [ -n "$(src_php | xargs -r grep -lE '(^|[^A-Za-z0-9_])__\(')" ] || return 0
    ls i18n/*.csv 2>/dev/null | grep -qv '/en_US\.csv$' \
        || { echo "__() is used but i18n/ has no locale besides en_US (add at least el_GR.csv / nl_NL.csv)"; return 1; }
}

has_tests() { [ -n "$(files 'Test/Unit/*' phpunit.xml phpunit.xml.dist phpstan.neon phpstan.neon.dist phpstan.dist.neon)" ]; }
check_tests_wired() {
    has_tests || return 0
    [ -f dev/ci/run.sh ] || [ -f composer.ci.json ] \
        || { echo "tests not run in CI: the module has Test/Unit or a phpstan/phpunit config but no composer.ci.json (see d-labsit/.github README)"; return 1; }
}

# Every D-Labs module is paid (Baycan 2026-12-02, #1151): proprietary, with the one
# text in templates/LICENSE-proprietary.md (article 11 of the general terms). A stray
# @license header (copied from another module) would say otherwise about that file.
# A Hyvä theme (magento2-theme) keeps its own licence.
check_licence() {
    local lic file want tags
    lic=$(composer_get license)
    file=$(ls LICENSE.md LICENSE 2>/dev/null | head -1)
    if [ "$(composer_get type)" = magento2-theme ]; then return 0; fi
    [ -n "$file" ] || { echo "no LICENSE.md"; return 1; }
    case $lic in
    proprietary)
        if [ -n "${MODULE_CI_DIR:-}" ] && [ -f "$MODULE_CI_DIR/templates/LICENSE-proprietary.md" ]; then
            want=$(cat "$MODULE_CI_DIR/templates/LICENSE-proprietary.md")
        else
            want=$(curl -fsSL "$RAW_BASE/templates/LICENSE-proprietary.md") || { echo "cannot fetch the licence template"; return 1; }
        fi
        diff <(echo "$want") <(cat "$file") >/dev/null \
            || { echo "$file differs from d-labsit/.github templates/LICENSE-proprietary.md: copy it verbatim"; return 1; } ;;
    *)
        echo "composer.json licence \"$lic\": every D-Labs module is proprietary (copy templates/LICENSE-proprietary.md)"; return 1 ;;
    esac
    tags=$(files '*.php' '*.phtml' '*.js' '*.xml' | xargs -r grep -HoiE '@license[[:space:]]+[^[:space:]*]+' \
        | grep -viE "@license[[:space:]]+$lic\$")
    [ -z "$tags" ] || { echo "@license headers that do not say $lic:"; echo "$tags"; return 1; }
}

OUTSIDE_CALL='HTTP\\Client|HTTP\\Adapter|GuzzleHttp|SoapClient'
# The documents of the outside party are the norm, not our memory of them (#1350): docs/supplier.json holds the limits and
# codes with their source and the day they were read, and a test takes its expectations from it.
#   {"supplier": "ELTA", "sources": [{"title": "...", "url": "https://..." or "file": "docs/...", "checked": "2026-12-24"}],
#    "limits": {"cust_title": 30}, "codes": {"error_code": ["0"]}, "note": "..."}
check_supplier_list() {
    local list tmp="" rc
    for list in "${SUPPLIER_LISTS_JSON:-}" "${MODULE_CI_DIR:+$MODULE_CI_DIR/standards/supplier-lists.json}" \
        "${SCRIPT_DIR:+$SCRIPT_DIR/../standards/supplier-lists.json}"; do
        [ -n "$list" ] && [ -f "$list" ] && break
        list=
    done
    if [ -z "$list" ]; then
        tmp=$(mktemp)
        curl -fsSL "$RAW_BASE/standards/supplier-lists.json" -o "$tmp" \
            || { rm -f -- "$tmp"; echo "cannot fetch $RAW_BASE/standards/supplier-lists.json"; return 1; }
        list=$tmp
    fi
    local calls=0 used=0
    [ -n "$(src_php | xargs -r grep -lE "$OUTSIDE_CALL")" ] && calls=1
    [ -n "$(files 'Test/*.php' '*/Test/*.php' | xargs -r grep -lF 'docs/supplier.json')" ] && used=1
    SUPPLIER_LISTS=$list CALLS=$calls USED=$used php <<'PHP'
<?php
declare(strict_types=1);
$lists = json_decode((string) file_get_contents((string) getenv('SUPPLIER_LISTS')), true);
$name = (string) (json_decode((string) @file_get_contents('composer.json'), true)['name'] ?? '');
if (isset($lists['without'][$name]) || (!isset($lists['modules'][$name]) && getenv('CALLS') !== '1')) { exit(0); }
$fail = [];
if (!isset($lists['modules'][$name])) { $fail[] = "$name calls an outside party and is in neither list of standards/supplier-lists.json"; }
$list = json_decode((string) @file_get_contents('docs/supplier.json'), true);
if (!is_array($list)) {
    $fail[] = 'docs/supplier.json is missing or not valid JSON: list the limits and codes of ' . ($lists['modules'][$name] ?? 'the outside party');
} else {
    if (!is_string($list['supplier'] ?? null) || $list['supplier'] === '') { $fail[] = '"supplier" is missing'; }
    if (!is_array($list['sources'] ?? null) || $list['sources'] === []) { $fail[] = '"sources" is missing'; }
    foreach ((array) ($list['sources'] ?? []) as $i => $s) {
        $file = (string) ($s['file'] ?? '');
        if (!str_starts_with((string) ($s['url'] ?? ''), 'https://') && ($file === '' || !is_file($file))) { $fail[] = "sources[$i]: \"url\" (https) or an existing \"file\""; }
        $day = DateTimeImmutable::createFromFormat('!Y-m-d', (string) ($s['checked'] ?? ''));
        if (!$day || $day->format('Y-m-d') !== $s['checked']) { $fail[] = "sources[$i]: \"checked\" is the day it was read, as 2026-12-24"; }
        elseif ($day < new DateTimeImmutable('-200 days')) { $fail[] = "sources[$i]: read on {$s['checked']}, longer than 200 days ago: read it again and correct the list"; }
    }
    if (empty($list['limits']) && empty($list['codes'])) { $fail[] = 'neither "limits" nor "codes"'; }
    foreach ((array) ($list['limits'] ?? []) as $field => $max) {
        if (!is_int($max) && !is_float($max)) { $fail[] = "limits.$field: a number"; }
    }
    if (getenv('USED') !== '1') { $fail[] = 'no test reads docs/supplier.json: take the expectations from it, not from our own code'; }
}
echo implode("\n", $fail), $fail ? "\n" : '';
exit($fail ? 1 : 0);
PHP
    rc=$?
    [ -z "$tmp" ] || rm -f -- "$tmp"
    return $rc
}

# Text cut off on its way to or from an outside party (#1350): a telephone number of 15 digits, a barcode of 40 characters
# and a street name went out shortened, and nobody was told. A cut needs its reason; errors, logs and hashes are our own.
check_cuts() {
    local out
    [ -n "$(src_php | xargs -r grep -lE "$OUTSIDE_CALL")" ] || return 0
    out=$(src_php | xargs -r awk '{ if (/(mb_)?(substr|strcut|strimwidth)\(.*, 0, *[^ ]/ && !/\/\/ cut: ./ && before !~ /\/\/ cut: ./) print FILENAME ":" FNR ":" $0; before = $0 }' \
        | grep -vE '(===|!==|==) |[Ee]rror|getMessage|[Ll]ogger|loggable|[Rr]esponse|sprintf|__\(|hash|masked|snippet|\$(raw|body|respBody|payload|token|hex|revision|digits|prefix|locale|storeLocale)\b|, 0, \$(pos|at|start|space|open|cut|room)\)|, 0, 2\)')
    [ -z "$out" ] || { echo "$out"; echo "text is cut off: look up the limit of the other side, then refuse, split over a second field or cut on purpose with '// cut: <limit and why the loss is harmless>' on that line or the one above"; return 1; }
}

# A request parameter or cookie can be a list (?name[]=x). Casting a list to
# string raises a warning, and Magento turns every warning into an exception:
# the visitor gets a server error page. Four of our own bugs (#1382).
# Not for Adminhtml: there only a logged-in admin can type such an address.
# shortcut: only a (string) cast; trim($request->getParam()) without a cast breaks the same way, none in our code on 2026-12-27.
check_request_text_cast() {
    local out
    out=$(src_php | xargs -r grep -HnE '\(string\) *\$(this->)?_?(request|getRequest\(\))->(getParam|getPost|getPostValue|getQuery|getCookie)\(|\(string\) *\$this->getRequest\(\)->(getParam|getPost|getPostValue|getQuery|getCookie)\(' \
        | grep -v 'Adminhtml/')
    [ -z "$out" ] || { echo "$out"; echo "a request value cast straight to string: ?name[]=x gives a server error. Check it first: \$value = \$request->getParam('name'); \$text = is_string(\$value) ? \$value : '';"; return 1; }
}

# Order status standard (standards/ORDER-STATUS.md, #1372): Order Flow decides the status of every order, any other module
# reports what happened with one of the fixed messages in standards/order-status.json.
check_order_status() {
    local name list="" out known tmp="" rc=0
    name=$(composer_get name)
    [ "$name" = dlabsit/module-core ] && return 0
    for list in "${ORDER_STATUS_JSON:-}" "${MODULE_CI_DIR:+$MODULE_CI_DIR/standards/order-status.json}" \
        "${SCRIPT_DIR:+$SCRIPT_DIR/../standards/order-status.json}"; do
        [ -n "$list" ] && [ -f "$list" ] && break
        list=
    done
    if [ -z "$list" ]; then
        tmp=$(mktemp)
        curl -fsSL "$RAW_BASE/standards/order-status.json" -o "$tmp" \
            || { rm -f -- "$tmp"; echo "cannot fetch $RAW_BASE/standards/order-status.json"; return 1; }
        list=$tmp
    fi
    known=$(php -r 'echo implode("\n", array_keys(json_decode((string) file_get_contents($argv[1]), true)["messages"]));' "$list" | sort)
    [ -z "$tmp" ] || rm -f -- "$tmp"
    [ -n "$known" ] || { echo "order-status.json lists no messages"; return 1; }
    if [ "$name" = dlabsit/magento2-order-flow ]; then
        diff <(echo "$known") <(grep -ohE 'event name="dlabsit_order_[a-z_]+"' etc/events.xml | cut -d'"' -f2 | sort) \
            || { echo "etc/events.xml does not listen to exactly the messages of standards/order-status.json (< schema, > this module)"; return 1; }
        return 0
    fi
    out=$(src_php | xargs -r awk '{ if (/([oO]rder|\))->setStatus\(.*(Order|STATUS|status|\x27(pending|processing|complete|closed|canceled|holded))|[\x27"]sales_order_status(_state|_label)?[\x27"]|Model\\Order\\StatusFactory|->addStatusToHistory\(/ && /[oO]rder/ && !/\/\/ order-status: ./ && before !~ /\/\/ order-status: ./) print FILENAME ":" FNR ":" $0; before = $0 }')
    [ -z "$out" ] || { echo "$out"; echo "this module sets or adds an order status: report what happened with a dlabsit_order_* message instead (standards/ORDER-STATUS.md), or put '// order-status: <why>' on that line"; rc=1; }
    # dispatch('dlabsit_order_x', or report('x', in a class that builds the name
    out=$({ src_php | xargs -r grep -ohE "dispatch\(\s*'dlabsit_order_[a-z_]+'" | cut -d"'" -f2
        src_php | xargs -r grep -lE "'dlabsit_order_' \." | xargs -r grep -ohE "report\('[a-z_]+'" | sed -E "s/report\('(.*)'/dlabsit_order_\1/"
        } | sort -u | comm -23 - <(echo "$known"))
    [ -z "$out" ] || { echo "$out"; echo "unknown message: use one of standards/order-status.json, nobody listens to another name"; rc=1; }
    return $rc
}

# Order page standard (standards/ORDER-PAGE.md, #921): one panel per
# marketplace in the left column with its actions, no toolbar buttons, and
# courier panels that hide themselves on orders the marketplace ships. The
# schema standards/order-page.json lists every marketplace and courier module.
# Modules without a carrier, keep_on_edit or an order page layout are skipped
# before the schema is read.
order_page_schema() {
    local f
    for f in "${ORDER_PAGE_JSON:-}" "${MODULE_CI_DIR:+$MODULE_CI_DIR/standards/order-page.json}" \
        "${SCRIPT_DIR:+$SCRIPT_DIR/../standards/order-page.json}"; do
        if [ -n "$f" ] && [ -f "$f" ]; then echo "$f"; return 0; fi
    done
    return 1
}
check_order_page() {
    grep -qs -e '<keep_on_edit>' -e '<carriers>' etc/config.xml \
        || [ -n "$(files view/adminhtml/layout/sales_order_view.xml)" ] || return 0
    local schema tmp="" rc
    if ! schema=$(order_page_schema); then
        tmp=$(mktemp)
        curl -fsSL "$RAW_BASE/standards/order-page.json" -o "$tmp" \
            || { rm -f -- "$tmp"; echo "cannot fetch $RAW_BASE/standards/order-page.json"; return 1; }
        schema=$tmp
    fi
    ORDER_PAGE_SCHEMA=$schema php <<'PHP'
<?php
declare(strict_types=1);
$schemaFile = (string) getenv('ORDER_PAGE_SCHEMA');
$fail = [];
$add = static function (int $check, string $where, string $what) use (&$fail): void {
    $fail[] = "[check $check] $where: $what";
};
$tracked = array_flip(array_filter(explode("\n", (string) shell_exec('git ls-files 2>/dev/null'))));
$has = static fn (string $f): bool => isset($tracked[$f]);
$glob = static fn (string $re): array => array_values(array_filter(array_keys($tracked), static fn ($f) => (bool) preg_match($re, (string) $f)));
$read = static fn (string $f): string => $has($f) ? (string) file_get_contents($f) : '';
$xml = static function (string $f) use ($has): ?SimpleXMLElement {
    $x = $has($f) ? @simplexml_load_file($f) : false;
    return $x === false ? null : $x;
};
$srcPhp = $glob('#^(?!Test/|dev/).*\.php$#');
$srcTemplates = $glob('#^(?!Test/|dev/).*\.phtml$#');
$off = static fn ($node): bool => in_array((string) $node['disabled'], ['true', '1'], true);
$layouts = $glob('#^view/[^/]+/layout/.*\.xml$#');
$list = static fn (array $a): string => implode(', ', $a);

// The schema itself: a broken row would let a module pass for the wrong reason.
$schema = json_decode((string) @file_get_contents($schemaFile), true);
if (!is_array($schema)) { echo "$schemaFile: not valid JSON\n"; exit(1); }
$bad = [];
$strList = static fn ($v): bool => is_array($v) && array_is_list($v) && count(array_filter($v, 'is_string')) === count($v);
$seen = []; $codes = []; $allBlocks = [];
foreach (['marketplaces', 'couriers', 'not_couriers'] as $key) {
    if (!is_array($schema[$key] ?? null) || !array_is_list($schema[$key])) { $bad[] = "\"$key\" must be a list"; $schema[$key] = []; continue; }
    foreach ($schema[$key] as $i => $r) {
        $id = "{$key}[$i]";
        if (!is_array($r)) { $bad[] = "$id: must be an object"; continue; }
        $composer = $r['composer'] ?? null;
        if (!is_string($composer) || !preg_match('#^[a-z0-9_.-]+/[a-z0-9_.-]+$#', $composer)) { $bad[] = "$id: \"composer\" must be a composer name"; }
        elseif (isset($seen[$composer])) { $bad[] = "$id: $composer is already in {$seen[$composer]}"; }
        else { $seen[$composer] = $id; }
        if ($key === 'not_couriers') {
            if (!is_string($r['reason'] ?? null) || trim($r['reason']) === '') { $bad[] = "$id: \"reason\" says why it books no parcel"; }
            continue;
        }
        $code = $r['code'] ?? null;
        if (!is_string($code) || !preg_match('/^[a-z0-9]+$/', $code)) { $bad[] = "$id: \"code\" must be lowercase letters and digits"; $code = '?'; }
        elseif (isset($codes[$key][$code])) { $bad[] = "$id: code $code is used twice"; }
        $codes[$key][$code] = true;
        if (!is_string($r['name'] ?? null) || trim($r['name']) === '') { $bad[] = "$id: \"name\" is required"; }
        if ($key === 'marketplaces') {
            if (!in_array($r['status'] ?? null, ['active', 'no-orders-yet'], true)) { $bad[] = "$id: \"status\" is active or no-orders-yet"; }
            if (!in_array($r['ships'] ?? null, ['marketplace', 'per-order', 'shop'], true)) { $bad[] = "$id: \"ships\" is marketplace, per-order or shop"; }
            if (($r['panel_block'] ?? null) !== "dlabsit_{$code}_order_panel") { $bad[] = "$id: \"panel_block\" is dlabsit_{$code}_order_panel"; }
            if (!$strList($r['actions'] ?? null)) { $bad[] = "$id: \"actions\" is a list of action codes (may be empty)"; }
            if (!is_bool($r['state_guard'] ?? null)) { $bad[] = "$id: \"state_guard\" is true or false"; }
        } else {
            if (!$strList($r['blocks'] ?? null) || $r['blocks'] === []) { $bad[] = "$id: \"blocks\" lists its order-page blocks in display order"; continue; }
            foreach ($r['blocks'] as $b) {
                if (isset($allBlocks[$b])) { $bad[] = "$id: block $b is also listed for {$allBlocks[$b]}"; }
                $allBlocks[$b] = $r['name'] ?? $id;
            }
        }
    }
}
if (!is_string($schema['order_view']['composer'] ?? null)) { $bad[] = '"order_view": {"composer": ...} is required'; }
if ($bad) { echo "$schemaFile:\n  ", implode("\n  ", $bad), "\n"; exit(1); }

$name = (string) ((json_decode($read('composer.json'), true) ?: [])['name'] ?? '');
$row = static function (string $key) use ($schema, $name): ?array {
    foreach ($schema[$key] as $r) { if ($r['composer'] === $name) { return $r; } }
    return null;
};
$market = $row('marketplaces');
$courier = $row('couriers');
$config = $xml('etc/config.xml');
$keep = $config !== null && $config->xpath('//keep_on_edit') !== [];
$carrier = $config !== null && $config->xpath('/config/default/carriers/*') !== [];
$orderLayout = 'view/adminhtml/layout/sales_order_view.xml';
$orderPage = $xml($orderLayout);
$orderBlocks = array_map(static fn ($b) => (string) $b['name'], $orderPage?->xpath('//block[@name]') ?: []);

if ($keep) {
    // 1: every marketplace module is in the schema.
    if ($market === null) {
        $add(1, 'etc/config.xml', "keep_on_edit makes $name a marketplace module, but standards/order-page.json has no row for it."
            . ' Add one in d-labsit/.github (code, name, composer, status, ships, panel_block, actions, state_guard) and regenerate the table in ORDER-PAGE.md');
    } else {
        // 2: observer, layout handle and panel block in the left column.
        $handle = "dlabsit_{$market['code']}_order_view";
        $panel = $market['panel_block'];
        $observer = 'Observer/AddOrderPanelHandle.php';
        if (!$has($observer)) {
            $add(2, $observer, "missing: on sales_order_view it adds the layout handle $handle for an order from {$market['name']}, and nothing for other orders");
        } elseif (!preg_match("/['\"]{$handle}['\"]/", $read($observer))) {
            $add(2, $observer, "does not add the layout handle '$handle'");
        }
        $registered = false;
        foreach ($xml('etc/adminhtml/events.xml')?->xpath('//event[@name="layout_load_before"]/observer') ?: [] as $o) {
            $registered = $registered || (str_ends_with(ltrim((string) $o['instance'], '\\'), '\\Observer\\AddOrderPanelHandle') && !$off($o));
        }
        if (!$registered) {
            $add(2, 'etc/adminhtml/events.xml', 'register Observer\AddOrderPanelHandle on the event layout_load_before');
        }
        $layoutFile = "view/adminhtml/layout/$handle.xml";
        $block = $xml($layoutFile)?->xpath("//block[@name='$panel']")[0] ?? null;
        if (!$has($layoutFile)) {
            $add(2, $layoutFile, "missing: it puts block $panel (class <Vendor>\\<Module>\\Block\\Adminhtml\\Order\\Panel) in <referenceContainer name=\"left\"> after sales_order_tabs");
        } elseif ($block === null) {
            $add(2, $layoutFile, "has no block named $panel");
        } else {
            $parent = $block->xpath('parent::*')[0];
            if (!in_array($parent->getName(), ['referenceContainer', 'container'], true) || (string) $parent['name'] !== 'left') {
                $add(2, $layoutFile, "block $panel is not in container left: put it directly in <referenceContainer name=\"left\">");
            }
            if ((string) $block['after'] !== 'sales_order_tabs') {
                $add(2, $layoutFile, "block $panel needs after=\"sales_order_tabs\" (under the tabs menu, also without dlabsit/magento2-order-view)");
            }
            if (!str_ends_with(ltrim((string) $block['class'], '\\'), '\\Block\\Adminhtml\\Order\\Panel')) {
                $add(2, $layoutFile, "block $panel has class \"{$block['class']}\": use <Vendor>\\<Module>\\Block\\Adminhtml\\Order\\Panel");
            }
            if ((string) $block['template'] !== '' && !str_ends_with((string) $block['template'], '::order/panel.phtml')) {
                $add(2, $layoutFile, "block $panel has template \"{$block['template']}\": use order/panel.phtml");
            }
        }
        foreach (['Block/Adminhtml/Order/Panel.php', 'view/adminhtml/templates/order/panel.phtml'] as $f) {
            if (!$has($f)) { $add(2, $f, 'missing (the panel block and its template)'); }
        }

        // 3: who ships decides whether the courier panels hide themselves.
        $adds = [];
        foreach ($srcPhp as $f) {
            if (preg_match('/[\'"]dlabsit_order_marketplace_ships[\'"]/', $read($f))) { $adds[] = $f; }
        }
        foreach ($layouts as $f) {
            if (preg_match('/<update\s+handle\s*=\s*["\']dlabsit_order_marketplace_ships["\']/', $read($f))) { $adds[] = $f; }
        }
        $ships = $market['ships'];
        if ($ships !== 'shop' && $adds === []) {
            $add(3, $observer, "ships is \"$ships\" in standards/order-page.json, but nothing adds the layout handle dlabsit_order_marketplace_ships."
                . ' Add it in the observer (' . ($ships === 'marketplace' ? 'always, next to ' . $handle : 'when the marketplace ships this order')
                . '), so the courier panels hide themselves and nobody books a second parcel');
        }
        if ($ships === 'shop' && $adds !== []) {
            $add(3, $list($adds), 'adds the layout handle dlabsit_order_marketplace_ships, but ships is "shop" in standards/order-page.json:'
                . ' the shop books its own parcel, so the courier panels stay. Remove it, or correct ships in the schema');
        }
    }

    // 4: a marketplace module never names a courier block (a copied list misses the next courier module).
    $courierNamed = static function (string $f, array $named) use ($add, $allBlocks, $list): void {
        if ($named === []) { return; }
        $owners = $list(array_values(array_unique(array_map(static fn ($b) => $allBlocks[$b], $named))));
        $add(4, $f, 'names courier blocks ' . $list($named) . " ($owners). Remove them: add the layout handle dlabsit_order_marketplace_ships"
            . ' (check 3) and every courier module hides its own blocks');
    };
    foreach ($layouts as $f) {
        $dom = new DOMDocument();
        if (!@$dom->loadXML($read($f))) { continue; }
        $named = [];
        foreach ((new DOMXPath($dom))->query('//@*') as $attr) {
            if (isset($allBlocks[$attr->value])) { $named[$attr->value] = true; }
        }
        $courierNamed($f, array_keys($named));
    }
    foreach (array_merge($srcPhp, $srcTemplates) as $f) {
        preg_match_all('/[\'"]([a-z0-9_]+)[\'"]/', $read($f), $m);
        $courierNamed($f, array_values(array_unique(array_filter($m[1], static fn ($s) => isset($allBlocks[$s])))));
    }

    // 5: no toolbar buttons from a plugin on the order view block.
    $classes = [];
    foreach ($srcPhp as $f) {
        $ns = '';
        $tokens = array_values(array_filter(token_get_all($read($f)), static fn ($t) => !is_array($t) || !in_array($t[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT], true)));
        foreach ($tokens as $i => $t) {
            if (is_array($t) && $t[0] === T_NAMESPACE && is_array($tokens[$i + 1] ?? null)) {
                $ns = $tokens[$i + 1][1];
            } elseif (is_array($t) && $t[0] === T_CLASS && is_array($tokens[$i + 1] ?? null) && $tokens[$i + 1][0] === T_STRING
                && !(is_array($tokens[$i - 1] ?? null) && in_array($tokens[$i - 1][0], [T_DOUBLE_COLON, T_NEW], true))) {
                $classes[ltrim($ns . '\\' . $tokens[$i + 1][1], '\\')] = $f;
                break;
            }
        }
    }
    foreach (['etc/di.xml', 'etc/adminhtml/di.xml'] as $di) {
        foreach ($xml($di)?->xpath('//type') ?: [] as $type) {
            if (ltrim((string) $type['name'], '\\') !== 'Magento\Sales\Block\Adminhtml\Order\View') { continue; }
            foreach ($type->plugin as $plugin) {
                $f = $classes[ltrim((string) $plugin['type'], '\\')] ?? null;
                if (!$off($plugin) && $f !== null && preg_match('/->addButton\s*\(/', $read($f))) {
                    $add(5, $f, "adds a toolbar button to the order page (plugin on Magento\\Sales\\Block\\Adminhtml\\Order\\View in $di)."
                        . ' Actions are POST forms in the marketplace panel; removing a Magento button is fine');
                }
            }
        }
    }

    // 6: every form in the order templates is a POST with the admin form key.
    foreach ($glob('#^view/adminhtml/templates/order/.*\.phtml$#') as $f) {
        // An echo tag inside an attribute ends in a '>': neutralise PHP blocks so the tag regex sees whole tags.
        $s = (string) preg_replace_callback('/<\?(?:php|=)?.*?(?:\?>|$)/s', static fn ($m) => strtr($m[0], ['<' => '{', '>' => '}']), $read($f));
        preg_match_all('/<form\b([^>]*)>(.*?)(?:<\/form>|$)/is', $s, $forms, PREG_SET_ORDER | PREG_OFFSET_CAPTURE);
        foreach ($forms as $form) {
            $where = $f . ':' . (substr_count($s, "\n", 0, $form[0][1]) + 1);
            if (!preg_match('/(?<![\w-])method\s*=\s*["\']?post\b/i', $form[1][0])) {
                $add(6, $where, '<form> without method="post": every action is a POST form (GET changes nothing)');
            }
            if (!preg_match('/name\s*=\s*["\']form_key["\']|getBlockHtml\(\s*["\']formkey["\']\s*\)/', $form[0][0])) {
                $add(6, $where, '<form> without the admin form key: add <input type="hidden" name="form_key" value="<?= $escaper->escapeHtmlAttr($block->getFormKey()) ?>"/>');
            }
        }
    }
}

// 7: every courier module is in the schema and hides exactly its own blocks on the generic handle.
if ((!$keep && $carrier && $orderBlocks !== []) || $courier !== null) {
    if ($courier === null) {
        if ($row('not_couriers') === null) {
            $add(7, $orderLayout, "$name has a carrier (etc/config.xml) and order-page blocks (" . $list($orderBlocks) . '), so it is a courier module,'
                . ' but standards/order-page.json has no row for it. Add it to "couriers" (its blocks in display order) or, when it books no parcel, to "not_couriers" with the reason');
        }
    } else {
        $blocks = $courier['blocks'];
        $shipsFile = 'view/adminhtml/layout/dlabsit_order_marketplace_ships.xml';
        $x = $xml($shipsFile);
        if ($x === null) {
            $add(7, $shipsFile, 'missing: on an order the marketplace ships it removes this module\'s order-page blocks ('
                . $list($blocks) . ') with <referenceBlock name="..." remove="true"/>');
        } else {
            $removed = [];
            foreach ($x->xpath('//referenceBlock[@remove="true" or @remove="1"] | //remove[@name]') as $r) { $removed[] = (string) $r['name']; }
            if ($missing = array_diff($blocks, $removed)) {
                $add(7, $shipsFile, 'does not remove ' . $list($missing) . ': add <referenceBlock name="..." remove="true"/> for each');
            }
            if ($extra = array_diff($removed, $blocks)) {
                $add(7, $shipsFile, 'removes ' . $list($extra) . ', not a block of this module in standards/order-page.json: a courier module removes only its own blocks');
            }
        }
        if ($undeclared = array_diff($orderBlocks, $blocks)) {
            $add(7, $orderLayout, 'puts ' . $list($undeclared) . ' on the order page, but standards/order-page.json does not list it in "blocks":'
                . ' add it there (in display order), to dlabsit_order_marketplace_ships.xml and to the dlabsit/magento2-order-view list');
        }
        if ($phantom = array_diff($blocks, $orderBlocks)) {
            $add(7, $orderLayout, 'does not declare ' . $list($phantom) . ', which standards/order-page.json lists for this module: correct the schema');
        }
    }
}

// 8: dlabsit/magento2-order-view lists exactly the schema's panels, marketplaces first.
if ($name === $schema['order_view']['composer']) {
    $expected = [];
    foreach ($schema['marketplaces'] as $m) { if ($m['status'] === 'active') { $expected[] = $m['panel_block']; } }
    sort($expected);
    foreach ($schema['couriers'] as $c) { $expected = array_merge($expected, $c['blocks']); }
    $items = $orderPage?->xpath('//argument[@name="panels"]/item') ?: [];
    $actual = array_map(static fn ($i) => trim((string) $i), $items);
    if ($items === []) {
        $add(8, $orderLayout, 'no panel list (block argument "panels") found');
    } elseif ($actual !== $expected) {
        $add(8, $orderLayout, "the panel list differs from standards/order-page.json\n    expected: " . $list($expected)
            . "\n    found:    " . $list($actual)
            . "\n    Active marketplace panels first (alphabetical), then the courier blocks in schema order. A new module gets its schema row first");
    }
}

if ($fail) {
    echo implode("\n", $fail), "\n(standard: https://github.com/d-labsit/.github/blob/main/standards/ORDER-PAGE.md)\n";
    exit(1);
}
PHP
    rc=$?
    [ -z "$tmp" ] || rm -f -- "$tmp"
    return $rc
}

module_run() {
    local script
    if [ -n "${MODULE_CI_DIR:-}" ] && [ -f "$MODULE_CI_DIR/ci/module-run.sh" ]; then
        script=$MODULE_CI_DIR/ci/module-run.sh
    elif [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/module-run.sh" ]; then
        script=$SCRIPT_DIR/module-run.sh
    else
        bash <(curl -fsSL "$RAW_BASE/ci/module-run.sh"); return
    fi
    bash "$script"
}

# ci/test.sh sources this file for its functions: define, run nothing.
(return 0 2>/dev/null) && return 0

run "composer.json valid" check_composer
run "PHP syntax" check_php_lint
run "phpcs (Magento2, errors)" check_phpcs
run "XML well-formed" check_xml
run "amount fields refuse a decimal comma" check_decimal_comma
run "i18n complete" check_i18n
run "AGENTS.md up to date" check_agents
run "order page standard (standards/ORDER-PAGE.md)" check_order_page
run "order status standard (standards/ORDER-STATUS.md)" check_order_status
soft "db_schema whitelist" check_db_whitelist
soft "no version in composer.json" check_composer_version
soft "licence proprietary (terms art. 11)" check_licence
soft "module-core constraint bounded" check_core_constraint
soft "config under the dlabsit tab" per_module check_config_tab
soft "menu under Dlabsit_Core::dlabsit" per_module check_menu
soft "module info on the Core dashboard" per_module check_module_info
soft "ACL resources (AGENTS.md, ACL)" per_module check_acl
soft "no ObjectManager::getInstance()" check_object_manager
soft "no setup_version" check_setup_version
soft "i18n has a non-en_US locale" per_module check_i18n_locale
soft "tests wired into CI" check_tests_wired
soft "phpstan level 6" check_phpstan_level
soft "Magento2 warnings (severity 7+)" check_phpcs_warnings
soft "no session/cookie in cacheable code (Adobe TG 9)" check_session_in_cacheable_code
soft "around plugins have a reason (Adobe TG 4)" check_around_plugins
soft "no Helper classes" check_helper_classes
soft "GET actions do not change data (Adobe TG 15)" check_get_actions_change_data
soft "no text cut off without a reason" check_cuts
soft "request values checked before a string cast" check_request_text_cast
soft "supplier list (docs/supplier.json)" check_supplier_list
if [ -f dev/ci/run.sh ]; then
    run "module checks (dev/ci/run.sh)" bash dev/ci/run.sh
elif [ -f composer.ci.json ] && has_tests; then
    run "module checks (ci/module-run.sh)" module_run
fi

if [ ${#warned[@]} -gt 0 ]; then
    printf 'WARNING (fatal with DLABSIT_CI_STRICT=1): %s\n' "${warned[@]}"
fi
if [ ${#failed[@]} -gt 0 ]; then
    printf 'FAILED: %s\n' "${failed[@]}"
    exit 1
fi
echo "All checks passed."
