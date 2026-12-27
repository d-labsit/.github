#!/usr/bin/env bash
# Self-test of check_order_page (ci/check.sh, standards/ORDER-PAGE.md): compliant
# marketplace and courier modules pass, each broken rule fails with its check
# number and file, unknown modules are caught, the real schema is valid and the
# table in ORDER-PAGE.md equals order-page.json.
#   bash ci/test.sh
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CHECK=$ROOT/ci/check.sh
fails=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A small schema of its own, so the fixtures do not change with the real rows.
SCHEMA=$work/order-page.json
cat > "$SCHEMA" <<'JSON'
{
    "marketplaces": [
        {"code": "alpha", "name": "Alpha", "composer": "dlabsit/test-alpha", "status": "active", "ships": "marketplace",
         "panel_block": "dlabsit_alpha_order_panel", "actions": ["accept", "reject"], "state_guard": true},
        {"code": "beta", "name": "Beta", "composer": "dlabsit/test-beta", "status": "active", "ships": "shop",
         "panel_block": "dlabsit_beta_order_panel", "actions": [], "state_guard": false},
        {"code": "gamma", "name": "Gamma", "composer": "dlabsit/test-gamma", "status": "no-orders-yet", "ships": "per-order",
         "panel_block": "dlabsit_gamma_order_panel", "actions": [], "state_guard": false}
    ],
    "couriers": [
        {"code": "kite", "name": "Kite", "composer": "dlabsit/test-kite", "blocks": ["dlabsit_kite_order"]},
        {"code": "parcel", "name": "Parcel", "composer": "dlabsit/test-parcel", "blocks": ["dlabsit_parcel_order", "dlabsit_parcel_manual"]}
    ],
    "not_couriers": [
        {"composer": "dlabsit/test-pickup", "reason": "Store pickup, books no parcel."}
    ],
    "order_view": {"composer": "dlabsit/test-order-view"}
}
JSON

# module <dir>: an empty git repo; put <path>: a tracked file in it (content on stdin)
module() { mkdir -p "$work/$1" && git -C "$work/$1" init -q && cd "$work/$1" || exit 1; }
put() { mkdir -p "$(dirname "$1")" && cat > "$1" && git add "$1"; }
drop() { git rm -qf -- "$1"; }
expect() {   # [CALL=<check function>] expect <rc> <text the output must contain>...
    local want=$1; shift
    local out rc
    out=$(ORDER_PAGE_JSON=${JSON:-$SCHEMA} SUPPLIER_LISTS_JSON=$work/supplier-lists.json bash -c 'source "$1"; "$2"' _ "$CHECK" "${CALL:-check_order_page}" 2>&1); rc=$?
    if [ "$rc" != "$want" ]; then echo "FAIL $(basename "$PWD"): rc $rc, want $want"; echo "$out"; fails=$((fails + 1)); return; fi
    for t in "$@"; do
        grep -qF -- "$t" <<<"$out" || { echo "FAIL $(basename "$PWD"): output lacks '$t'"; echo "$out"; fails=$((fails + 1)); return; }
    done
    echo "ok   $(basename "$PWD") (rc $rc)"
}

composer() { put composer.json <<<"{\"name\": \"$1\", \"type\": \"magento2-module\"}"; }
config_marketplace() {
    put etc/config.xml <<'XML'
<?xml version="1.0"?>
<config><default><carriers><mp_shipping><model>X</model><keep_on_edit>1</keep_on_edit></mp_shipping></carriers></default></config>
XML
}
# marketplace <code> <composer> [ships-handle yes|no]: a module that follows the standard
marketplace() {
    local code=$1 composer_name=$2 ships=${3:-yes} Name
    Name=$(tr '[:lower:]' '[:upper:]' <<<"${code:0:1}")${code:1}
    composer "$composer_name"
    config_marketplace
    put etc/adminhtml/events.xml <<XML
<?xml version="1.0"?>
<config>
    <event name="layout_load_before">
        <observer name="dlabsit_${code}_order_panel_handle" instance="Dlabsit\\${Name}\\Observer\\AddOrderPanelHandle"/>
    </event>
</config>
XML
    {
        echo "<?php"
        echo "namespace Dlabsit\\$Name\\Observer;"
        echo "// Never adds dlabsit_order_marketplace_ships unless this marketplace ships the order."
        echo "class AddOrderPanelHandle"
        echo "{"
        echo "    public const HANDLE = 'dlabsit_${code}_order_view';"
        [ "$ships" = yes ] && echo "    public const SHIPS = 'dlabsit_order_marketplace_ships';"
        echo "}"
    } | put Observer/AddOrderPanelHandle.php
    put view/adminhtml/layout/dlabsit_${code}_order_view.xml <<XML
<?xml version="1.0"?>
<page>
    <body>
        <!-- <referenceBlock name="dlabsit_kite_order" remove="true"/> stays a comment: comments do not count -->
        <referenceContainer name="left">
            <block class="Dlabsit\\${Name}\\Block\\Adminhtml\\Order\\Panel" name="dlabsit_${code}_order_panel"
                   after="sales_order_tabs"/>
        </referenceContainer>
    </body>
</page>
XML
    put Block/Adminhtml/Order/Panel.php <<<"<?php namespace Dlabsit\\$Name\\Block\\Adminhtml\\Order; class Panel {}"
    put view/adminhtml/templates/order/panel.phtml <<'PHTML'
<section class="admin__page-section">
    <form method="post" action="<?= $escaper->escapeUrl($block->getActionUrl('accept')) ?>">
        <input type="hidden" name="form_key" value="<?= $escaper->escapeHtmlAttr($block->getFormKey()) ?>"/>
        <button type="submit" class="action-primary"><?= $escaper->escapeHtml(__('Accept')) ?></button>
    </form>
    <?php if ($block->canReject()): ?>
    <FORM action="<?= $escaper->escapeUrl($block->getActionUrl('reject')) ?>" method='POST'
          onsubmit="return confirm('<?= $escaper->escapeJs(__('Reject?')) ?>')">
        <?= $block->getBlockHtml('formkey') ?>
        <button type="submit" class="action-default"><?= $escaper->escapeHtml(__('Reject')) ?></button>
    </FORM>
    <?php endif; ?>
    <a class="action-default" href="<?= $escaper->escapeUrl($block->getVoucherUrl()) ?>">Print voucher</a>
</section>
PHTML
}
# courier <composer> <block>...: a module with a carrier and order-page blocks, without the ships layout
courier_base() {
    composer "$1"; shift
    put etc/config.xml <<'XML'
<?xml version="1.0"?>
<config><default><carriers><kite><model>X</model></kite></carriers></default></config>
XML
    {
        echo '<?xml version="1.0"?>'
        echo '<page><body><referenceContainer name="order_additional_info">'
        for b in "$@"; do echo "<block class=\"X\" name=\"$b\"/>"; done
        echo '</referenceContainer></body></page>'
    } | put view/adminhtml/layout/sales_order_view.xml
}
ships_layout() {   # ships_layout <block>...: dlabsit_order_marketplace_ships.xml removing these blocks
    {
        echo '<?xml version="1.0"?>'
        echo '<page><body>'
        for b in "$@"; do echo "<referenceBlock name=\"$b\" remove=\"true\"/>"; done
        echo '</body></page>'
    } | put view/adminhtml/layout/dlabsit_order_marketplace_ships.xml
}
order_view() {   # order_view <panel>...: the order-view module with this panel list
    composer dlabsit/test-order-view
    {
        echo '<?xml version="1.0"?>'
        echo '<page xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><body><referenceContainer name="left">'
        echo '<block class="Magento\Backend\Block\Template" name="dlabsit_order_view_panels" after="sales_order_tabs">'
        echo '<arguments><argument name="panels" xsi:type="array">'
        for p in "$@"; do echo "<item name=\"${p}\" xsi:type=\"string\">$p</item>"; done
        echo '</argument></arguments></block></referenceContainer>'
        for p in "$@"; do echo "<move element=\"$p\" destination=\"dlabsit_order_view_panels\"/>"; done
        echo '</body></page>'
    } | put view/adminhtml/layout/sales_order_view.xml
}

# --- marketplaces -------------------------------------------------------------
module marketplace-ships-good; marketplace alpha dlabsit/test-alpha
expect 0

module marketplace-shop-good; marketplace beta dlabsit/test-beta no
put etc/adminhtml/di.xml <<'XML'
<?xml version="1.0"?>
<config><type name="Magento\Sales\Block\Adminhtml\Order\View"><plugin name="x" type="Dlabsit\Beta\Plugin\HideMailButton"/></type></config>
XML
put Plugin/HideMailButton.php <<<'<?php namespace Dlabsit\Beta\Plugin; class HideMailButton { public function beforeSetLayout($s) { $s->removeButton("send_notification"); } }'
expect 0

module marketplace-unknown; marketplace delta dlabsit/test-delta
expect 1 "[check 1] etc/config.xml" "dlabsit/test-delta" "has no row"

module marketplace-no-orders-yet-still-checked; marketplace gamma dlabsit/test-gamma
drop view/adminhtml/layout/dlabsit_gamma_order_view.xml
expect 1 "[check 2] view/adminhtml/layout/dlabsit_gamma_order_view.xml: missing"

module marketplace-no-observer; marketplace alpha dlabsit/test-alpha
drop Observer/AddOrderPanelHandle.php
put etc/adminhtml/events.xml <<<'<?xml version="1.0"?><config/>'
expect 1 "[check 2] Observer/AddOrderPanelHandle.php: missing" "[check 2] etc/adminhtml/events.xml"

module marketplace-panel-not-left; marketplace alpha dlabsit/test-alpha
put view/adminhtml/layout/dlabsit_alpha_order_view.xml <<'XML'
<?xml version="1.0"?>
<page><body><referenceContainer name="order_additional_info">
    <block class="Dlabsit\Alpha\Block\Adminhtml\Order\Info" name="dlabsit_alpha_order_panel"/>
</referenceContainer></body></page>
XML
expect 1 "[check 2] view/adminhtml/layout/dlabsit_alpha_order_view.xml: block dlabsit_alpha_order_panel is not in container left" \
    'needs after="sales_order_tabs"' 'Block\Adminhtml\Order\Panel'

module marketplace-ships-without-handle; marketplace alpha dlabsit/test-alpha no
expect 1 '[check 3] Observer/AddOrderPanelHandle.php: ships is "marketplace"'

module marketplace-shop-with-handle; marketplace beta dlabsit/test-beta yes
expect 1 '[check 3] Observer/AddOrderPanelHandle.php: adds the layout handle dlabsit_order_marketplace_ships, but ships is "shop"'

module marketplace-ships-handle-in-layout; marketplace alpha dlabsit/test-alpha no
put view/adminhtml/layout/dlabsit_alpha_order_view.xml <<'XML'
<?xml version="1.0"?>
<page><update handle='dlabsit_order_marketplace_ships'/><body><referenceContainer name="left">
    <block class="Dlabsit\Alpha\Block\Adminhtml\Order\Panel" name="dlabsit_alpha_order_panel" after="sales_order_tabs"/>
</referenceContainer></body></page>
XML
expect 0

module marketplace-removes-courier; marketplace alpha dlabsit/test-alpha
put view/adminhtml/layout/dlabsit_alpha_order_view_no_courier.xml <<'XML'
<?xml version="1.0"?>
<page><body><referenceBlock name="dlabsit_kite_order" remove="true"/><referenceBlock name="dlabsit_parcel_manual" remove="true"/></body></page>
XML
put Model/Hide.php <<<'<?php namespace Dlabsit\Alpha\Model; class Hide { public function run($l) { $l->unsetElement("dlabsit_parcel_order"); } }'
expect 1 "[check 4] view/adminhtml/layout/dlabsit_alpha_order_view_no_courier.xml: names courier blocks dlabsit_kite_order, dlabsit_parcel_manual (Kite, Parcel)" \
    "[check 4] Model/Hide.php: names courier blocks dlabsit_parcel_order (Parcel)"

module marketplace-toolbar-button; marketplace alpha dlabsit/test-alpha
put etc/di.xml <<'XML'
<?xml version="1.0"?>
<config><type name="\Magento\Sales\Block\Adminhtml\Order\View"><plugin name="buttons" type="Dlabsit\Alpha\Plugin\OrderViewButtons"/></type></config>
XML
put Plugin/OrderViewButtons.php <<<'<?php namespace Dlabsit\Alpha\Plugin; class OrderViewButtons { public function beforeSetLayout($s) { $s->addButton("alpha_accept", []); } }'
expect 1 "[check 5] Plugin/OrderViewButtons.php: adds a toolbar button" "etc/di.xml"

module marketplace-bad-forms; marketplace alpha dlabsit/test-alpha
put view/adminhtml/templates/order/actions/extra.phtml <<'PHTML'
<div>
<form action="<?= $escaper->escapeUrl($block->getUrl('x')) ?>">
    <input type="hidden" name="form_key" value="<?= $escaper->escapeHtmlAttr($block->getFormKey()) ?>"/>
</form>
<form method="post" action="<?= $escaper->escapeUrl($block->getUrl('y')) ?>">
    <button type="submit">Go</button>
</form>
</div>
PHTML
expect 1 '[check 6] view/adminhtml/templates/order/actions/extra.phtml:2: <form> without method="post"' \
    "[check 6] view/adminhtml/templates/order/actions/extra.phtml:5: <form> without the admin form key"

module marketplace-wrong-handle-and-files; marketplace alpha dlabsit/test-alpha
sed -i 's/dlabsit_alpha_order_view/dlabsit_alpha_view/' Observer/AddOrderPanelHandle.php && git add Observer/AddOrderPanelHandle.php
sed -i 's|after="sales_order_tabs"|after="sales_order_tabs" template="Dlabsit_Alpha::order/info.phtml"|' view/adminhtml/layout/dlabsit_alpha_order_view.xml
git add view/adminhtml/layout/dlabsit_alpha_order_view.xml
drop Block/Adminhtml/Order/Panel.php; drop view/adminhtml/templates/order/panel.phtml
expect 1 "[check 2] Observer/AddOrderPanelHandle.php: does not add the layout handle 'dlabsit_alpha_order_view'" \
    'has template "Dlabsit_Alpha::order/info.phtml"' "[check 2] Block/Adminhtml/Order/Panel.php: missing" \
    "[check 2] view/adminhtml/templates/order/panel.phtml: missing"

module marketplace-layout-without-block; marketplace alpha dlabsit/test-alpha
put view/adminhtml/layout/dlabsit_alpha_order_view.xml <<<'<?xml version="1.0"?><page><body><referenceContainer name="left"/></body></page>'
expect 1 "[check 2] view/adminhtml/layout/dlabsit_alpha_order_view.xml: has no block named dlabsit_alpha_order_panel"

module marketplace-disabled-observer; marketplace alpha dlabsit/test-alpha
sed -i 's|AddOrderPanelHandle"/>|AddOrderPanelHandle" disabled="1"/>|' etc/adminhtml/events.xml && git add etc/adminhtml/events.xml
expect 1 "[check 2] etc/adminhtml/events.xml: register"

module marketplace-disabled-button-plugin; marketplace alpha dlabsit/test-alpha
put etc/di.xml <<'XML'
<?xml version="1.0"?>
<config><type name="Magento\Sales\Block\Adminhtml\Order\View"><plugin name="buttons" type="Dlabsit\Alpha\Plugin\OrderViewButtons" disabled="true"/></type></config>
XML
put Plugin/OrderViewButtons.php <<<'<?php namespace Dlabsit\Alpha\Plugin; class OrderViewButtons { public function beforeSetLayout($s) { $s->addButton("alpha_accept", []); } }'
expect 0

module marketplace-courier-in-template; marketplace alpha dlabsit/test-alpha
put view/adminhtml/templates/order/couriers.phtml <<<"<div><?= \$block->getLayout()->getBlock('dlabsit_kite_order')?->toHtml() ?></div>"
expect 1 "[check 4] view/adminhtml/templates/order/couriers.phtml: names courier blocks dlabsit_kite_order (Kite)"

module marketplace-loose-forms; marketplace alpha dlabsit/test-alpha
put view/adminhtml/templates/order/loose.phtml <<'PHTML'
<form method="get" data-method="post" action="<?= $escaper->escapeUrl($block->getUrl('x')) ?>">
    <input type="hidden" name="form_key" value="<?= $escaper->escapeHtmlAttr($block->getFormKey()) ?>"/>
</form>
<form method="post" action="<?= $escaper->escapeUrl($block->getUrl('y')) ?>">
    <span data-key="<?= $block->getFormKey() ?>"></span>
</form>
PHTML
expect 1 '[check 6] view/adminhtml/templates/order/loose.phtml:1: <form> without method="post"' \
    "[check 6] view/adminhtml/templates/order/loose.phtml:4: <form> without the admin form key"

module row-without-keep-on-edit-skipped; composer dlabsit/test-gamma
put etc/config.xml <<<'<?xml version="1.0"?><config><default><carriers><g><model>X</model></g></carriers></default></config>'
expect 0

# --- couriers -----------------------------------------------------------------
module courier-good; courier_base dlabsit/test-parcel dlabsit_parcel_order dlabsit_parcel_manual
ships_layout dlabsit_parcel_manual dlabsit_parcel_order
expect 0

module courier-no-ships-layout; courier_base dlabsit/test-kite dlabsit_kite_order
expect 1 "[check 7] view/adminhtml/layout/dlabsit_order_marketplace_ships.xml: missing"

module courier-wrong-blocks; courier_base dlabsit/test-parcel dlabsit_parcel_order dlabsit_parcel_manual dlabsit_parcel_new
ships_layout dlabsit_parcel_order dlabsit_kite_order
expect 1 "[check 7] view/adminhtml/layout/dlabsit_order_marketplace_ships.xml: does not remove dlabsit_parcel_manual" \
    "removes dlabsit_kite_order, not a block of this module" \
    "[check 7] view/adminhtml/layout/sales_order_view.xml: puts dlabsit_parcel_new on the order page"

module courier-schema-phantom-block; courier_base dlabsit/test-parcel dlabsit_parcel_order
ships_layout dlabsit_parcel_order dlabsit_parcel_manual
expect 1 "[check 7] view/adminhtml/layout/sales_order_view.xml: does not declare dlabsit_parcel_manual"

module courier-unknown; courier_base dlabsit/test-swift dlabsit_swift_order
expect 1 "[check 7] view/adminhtml/layout/sales_order_view.xml: dlabsit/test-swift has a carrier" '"not_couriers"'

module not-a-courier; courier_base dlabsit/test-pickup dlabsit_pickup_panel
expect 0

# --- order-view ---------------------------------------------------------------
module order-view-good
order_view dlabsit_alpha_order_panel dlabsit_beta_order_panel dlabsit_kite_order dlabsit_parcel_order dlabsit_parcel_manual
expect 0

module order-view-wrong
order_view dlabsit_kite_order dlabsit_parcel_order dlabsit_parcel_manual dlabsit_alpha_order_panel dlabsit_gamma_order_panel
expect 1 "[check 8] view/adminhtml/layout/sales_order_view.xml: the panel list differs" \
    "expected: dlabsit_alpha_order_panel, dlabsit_beta_order_panel, dlabsit_kite_order, dlabsit_parcel_order, dlabsit_parcel_manual"

module order-view-no-list; composer dlabsit/test-order-view
put view/adminhtml/layout/sales_order_view.xml <<<'<?xml version="1.0"?><page><body><block class="X" name="x"/></body></page>'
expect 1 '[check 8] view/adminhtml/layout/sales_order_view.xml: no panel list'

# --- the schema ---------------------------------------------------------------
module unrelated-module-skipped; composer dlabsit/test-webp
put etc/config.xml <<<'<?xml version="1.0"?><config><default/></config>'
JSON=$work/does-not-exist.json expect 0

module schema-broken; marketplace alpha dlabsit/test-alpha
php -r '$j = json_decode(file_get_contents($argv[1]), true); $j["marketplaces"][1]["ships"] = "us";
    $j["marketplaces"][0]["status"] = "live"; $j["marketplaces"][2]["panel_block"] = "gamma_panel";
    $j["marketplaces"][2]["state_guard"] = "yes"; $j["couriers"][0]["blocks"][] = "dlabsit_parcel_order";
    $j["couriers"][1]["composer"] = "dlabsit/test-alpha"; unset($j["not_couriers"][0]["reason"]);
    file_put_contents($argv[2], json_encode($j));' "$SCHEMA" "$work/broken.json"
JSON=$work/broken.json expect 1 'marketplaces[1]: "ships" is marketplace, per-order or shop' "couriers[1]: dlabsit/test-alpha is already in marketplaces[0]" \
    'marketplaces[0]: "status" is active or no-orders-yet' 'marketplaces[2]: "panel_block" is dlabsit_gamma_order_panel' \
    'marketplaces[2]: "state_guard" is true or false' "block dlabsit_parcel_order is also listed for Kite" 'not_couriers[0]: "reason"'
printf '{"marketplaces": [' > "$work/not-json.json"
JSON=$work/not-json.json expect 1 "not-json.json: not valid JSON"

# The real standards/order-page.json: valid, and a module on the order page that is in no list passes.
module real-schema-valid; composer dlabsit/test-gift
put view/adminhtml/layout/sales_order_view.xml <<<'<?xml version="1.0"?><page><body><block class="X" name="dlabsit_gift_panel"/></body></page>'
JSON=$ROOT/standards/order-page.json expect 0

# --- text cut off without a reason (check_cuts) --------------------------------
CALL=check_cuts
module cut-in-a-connection; composer dlabsit/test-kite
put Model/Client.php <<<'<?php use Magento\Framework\HTTP\Client\Curl;'
put Model/Voucher.php <<<'<?php $a = ["phone" => mb_substr($phone, 0, 15)];'
expect 1 'Model/Voucher.php:1:' 'text is cut off'
put Model/Voucher.php <<'PHP'
<?php
// cut: 30 characters allowed by Kite; the order keeps the full name
$a = mb_substr($name, 0, 30);
$b = mb_substr($city, 0, 40); // cut: 40 allowed, no place name is longer
$row->setError(mb_substr($e->getMessage(), 0, 255));
if (substr($zip, 0, 3) === '101') { return; }
PHP
expect 0
module cut-without-a-connection; composer dlabsit/test-webp
put Model/Text.php <<<'<?php $a = mb_substr($phone, 0, 15);'
expect 0

# --- request value cast to string (check_request_text_cast) --------------------
CALL=check_request_text_cast
module request-cast; composer dlabsit/test-kite
put Controller/Find.php <<<'<?php $a = trim((string) $this->getRequest()->getParam("q"));'
expect 1 'Controller/Find.php:1:' 'gives a server error'
put Controller/Find.php <<<'<?php $a = (string) $this->request->getPost("q");'
expect 1 'Controller/Find.php:1:'
put Controller/Find.php <<'PHP'
<?php
$value = $this->getRequest()->getParam('q');
$text = is_string($value) ? trim($value) : '';
$id = (int) $this->getRequest()->getParam('id');
$name = (string) $order->getParam('name');
PHP
expect 0
put Controller/Adminhtml/Find.php <<<'<?php $a = (string) $this->getRequest()->getParam("q");'
expect 0

# --- the supplier list (check_supplier_list) -----------------------------------
CALL=check_supplier_list
printf '{"modules": {"dlabsit/test-kite": "Kite"}, "without": {"dlabsit/test-own": "our own server"}}' > "$work/supplier-lists.json"
module supplier-list; composer dlabsit/test-kite
expect 1 'docs/supplier.json is missing' 'limits and codes of Kite'
today=$(date +%F)
put docs/supplier.json <<<"{\"supplier\": \"Kite\", \"sources\": [{\"title\": \"Manual\", \"url\": \"https://kite.example/api\", \"checked\": \"$today\"}], \"limits\": {\"name\": 30}}"
expect 1 'no test reads docs/supplier.json'
put Test/Unit/SupplierListTest.php <<<'<?php $list = "docs/supplier.json";'
expect 0
put docs/supplier.json <<<'{"supplier": "Kite", "sources": [{"title": "Manual", "file": "docs/gone.pdf", "checked": "2020-01-31"}], "limits": {"name": "30"}}'
expect 1 'sources[0]: "url" (https) or an existing "file"' 'longer than 200 days ago' 'limits.name: a number'
module supplier-unknown; composer dlabsit/test-new
put Model/Client.php <<<'<?php use GuzzleHttp\Client;'
expect 1 'dlabsit/test-new calls an outside party and is in neither list'
composer dlabsit/test-own; expect 0
composer dlabsit/test-webp; drop Model/Client.php; expect 0

# --- amount fields and the decimal comma (check_decimal_comma) -----------------
CALL=check_decimal_comma
module decimal-comma; composer dlabsit/test-kite
put etc/adminhtml/system.xml <<<'<config><validate>validate-zero-or-greater</validate></config>'
expect 1 'etc/adminhtml/system.xml' 'add validate-number'
put etc/adminhtml/system.xml <<<'<config><validate>validate-number validate-zero-or-greater</validate></config>'
expect 0
put etc/adminhtml/system.xml <<<'<config><validate>validate-digits validate-greater-than-zero</validate></config>'
expect 0
module decimal-comma-none; composer dlabsit/test-kite; expect 0
unset CALL
# --- who decides the order status (check_order_status) --------------------------
CALL=check_order_status
export ORDER_STATUS_JSON=$ROOT/standards/order-status.json
module status-set; composer dlabsit/test-kite
put Model/Order.php <<<'<?php $order->setStatus(Order::STATE_PROCESSING);'
expect 1 'Model/Order.php:1' 'sets or adds an order status'
put Model/Order.php <<<'<?php $order->setStatus("x_shipped"); // order-status: the reason'
expect 0
put Model/Order.php <<<'<?php $product->setStatus(Status::STATUS_ENABLED); $row->setStatus($status);'
expect 0
module status-new; composer dlabsit/test-kite
put Setup/Patch/Data/Add.php <<<"<?php \$db->insert(\$this->table('sales_order_status'), []); // order"
expect 1 'Setup/Patch/Data/Add.php:1'
module status-message; composer dlabsit/test-kite
put Model/Sync.php <<<"<?php \$this->events->dispatch('dlabsit_order_picked_up', ['order_id' => 1]);"
expect 0
put Model/Sync.php <<<"<?php \$this->events->dispatch('dlabsit_order_on_its_way', ['order_id' => 1]);"
expect 1 'dlabsit_order_on_its_way' 'unknown message'
put Model/Sync.php <<<"<?php \$this->report('arrived', \$o); \$this->events->dispatch('dlabsit_order_' . \$what, []);"
expect 1 'dlabsit_order_arrived'
module status-flow; composer dlabsit/magento2-order-flow
put etc/events.xml <<<'<config><event name="dlabsit_order_delivered"/></config>'
expect 1 'does not listen to exactly the messages'
unset CALL ORDER_STATUS_JSON

cd "$ROOT" || exit 1
if diff <(php -r 'echo implode("\n", array_keys(json_decode(file_get_contents("standards/order-status.json"), true)["messages"])), "\n";') \
    <(grep -oE '^\| `dlabsit_order_[a-z_]+`' standards/ORDER-STATUS.md | tr -d '|` '); then echo "ok   ORDER-STATUS.md table equals order-status.json"
else echo "FAIL ORDER-STATUS.md table differs from order-status.json"; fails=$((fails + 1)); fi
if php standards/order-page-table.php --check; then echo "ok   ORDER-PAGE.md table equals order-page.json"
else echo "FAIL ORDER-PAGE.md table differs from order-page.json"; fails=$((fails + 1)); fi

echo "$fails failure(s)"
exit $((fails > 0))
