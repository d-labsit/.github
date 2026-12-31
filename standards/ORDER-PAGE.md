# Standard: marketplace and courier panels on the admin order page

Decided by D-Labs on 2026-12-13 (Vikunja #921): one panel per marketplace in
the left column, the same for every marketplace, and a schema plus a CI check
so that future modules follow it automatically.

It applies to every d-labsit module that brings orders in from an outside
channel (a **marketplace** module) or books parcels (a **courier** module).
`ci/check.sh` (`check_order_page`) enforces the measurable parts in every
module's CI; `order-page.json` is the schema it reads, and the tables at the
end of this file are generated from it.

Why: every marketplace module did the order page its own way (toolbar
buttons, a left panel, a box at the bottom of the Information tab, nothing),
and orders that the marketplace ships still showed the shop's courier panels
(ELTA, Courier Center, BOX NOW): a second parcel could be booked for them.

Import behaviour (locks, mails, a second order, stock) is not part of this
standard or its schema.

## Which modules

- **Marketplace module**: its `etc/config.xml` contains `keep_on_edit` (Core's
  marketplace order-edit mechanism, #926). A new marketplace falls under the
  standard the moment it gets `keep_on_edit`.
- **Courier module**: it has a carrier in `etc/config.xml`, no `keep_on_edit`,
  and puts blocks on `sales_order_view`. A module that matches but books no
  parcel (store pickup, cash on delivery) is listed under `not_couriers` with
  the reason, so it is a decision on record and not an oversight.
- **dlabsit/magento2-order-view** arranges the left column (rule 4).

## Rule 1: one panel per marketplace, left column, only on its own orders

- Observer `Observer\AddOrderPanelHandle` on event `layout_load_before`
  (`etc/adminhtml/events.xml`). For `full_action_name === 'sales_order_view'`
  and an order that came from this marketplace it adds the layout handle
  `dlabsit_<code>_order_view`. Nothing for other orders. Write the handle as a
  string literal (`public const HANDLE = 'dlabsit_<code>_order_view';`), so CI
  can find it.
- Layout `view/adminhtml/layout/dlabsit_<code>_order_view.xml`: block
  `dlabsit_<code>_order_panel` (class `<Vendor>\<Module>\Block\Adminhtml\Order\Panel`,
  template `order/panel.phtml`) in `referenceContainer name="left"` with
  `after="sales_order_tabs"`. That also works without
  dlabsit/magento2-order-view (mistlampen.nl).
- Panel content, in this order: section title = the marketplace name; status
  (a human label, an unknown state shown as the raw value); the marketplace
  reference (plus a link to the order in the marketplace's seller panel when
  such a URL exists); courier and tracking when known; the last error
  (`message message-error`) when there is one; then the actions.
- A marketplace without manual actions still gets the panel (information
  only).

## Rule 2: actions live in the panel, never in the page toolbar

- No `addButton` on `Magento\Sales\Block\Adminhtml\Order\View` from a
  marketplace module. Removing a Magento button (eBay's `HideOrderMailButton`)
  is fine.
- Each action is a real `<form method="post">` with the admin `form_key`; its
  controller implements `HttpPostActionInterface` and has its own ACL resource.
- Only actions that are valid for the current state are shown. An unknown or
  empty state shows all actions (fail open), so a stale local state never hides
  the button the operator needs.
- The controller checks the same state again server-side (the page can be
  stale) and refuses with a clear message.
- Styling: the logical next step `action-primary`, the rest `action-default`.
  Short labels without a marketplace prefix (the panel title already says it).
  A confirm (`onsubmit="return confirm(...)"`) only on destructive actions
  (reject, cancel, cancel voucher), not on print, download or refresh.

## Rule 3: who ships is declared per marketplace; courier panels hide themselves

- Each marketplace declares `ships` in the schema: `marketplace` (always the
  marketplace's courier or voucher), `per-order` (depends on the order, e.g.
  Trendyol seller-paid packages, TikTok's own courier versus TikTok's) or
  `shop` (the shop books its own parcel, e.g. eBay).
- When the marketplace ships the order, its observer also adds the generic
  handle `dlabsit_order_marketplace_ships` (a string literal too, or
  `<update handle="dlabsit_order_marketplace_ships"/>` in its layout when the
  marketplace always ships). A `ships=shop` module never adds it.
- **Each courier module** has `view/adminhtml/layout/dlabsit_order_marketplace_ships.xml`,
  which removes its own order-page blocks (`<referenceBlock name="..." remove="true"/>`).
  Marketplace modules never name courier blocks: a copied list would silently
  bring double booking back with the next courier module.

## Rule 4: fixed order in the left column (dlabsit/magento2-order-view)

- order-view's panel list: first the marketplace panels
  (`dlabsit_<code>_order_panel`, alphabetical), then the courier panels in the
  schema's order. Only one marketplace panel is ever on a page.
- Every block of the schema is in that list, and nothing else. A marketplace
  with status `no-orders-yet` joins the list when it becomes `active`.

## Rule 5: a courier panel says where the parcel is, and cancels only what is still in the shop

Decided by D-Labs on 2026-12-27 (Vikunja #1385), after ELTA turned out to cancel a voucher whose parcel it already had.

- The panel shows the courier's last word on the parcel (what, place, when), when the courier was asked, the history and
  a button to ask again. Whoever asks the courier stores the answer, without customer data; storing it never breaks the
  delivery check.
- A click on cancel asks the courier first and then decides on the server:

  | The parcel | What happens |
  | --- | --- |
  | in the shop (no scan yet) | cancelled at the courier, Core is told (`VoucherCancellationInterface`) |
  | on its way or delivered | refused, with where the parcel is; the panel has no cancel button |
  | returned | the voucher goes off the order, nothing goes to the courier, Core is not told; a new one goes on the same shipment |
  | lost (the courier says so, or no scan for 14 days) | the same, and the number stays as a track with carrier `custom`; the message says to lower the stock by hand for goods sent again |
  | the courier does not answer | refused, nothing changes |

- "In the shop" is what the courier says positively. An answer the module cannot read is no answer.
- Another voucher of the same order that is not returned or lost: a returned or lost one stays on the order, because Core
  would only see the other one and call the whole order delivered.

## Schema (`order-page.json`)

One row per marketplace and courier module, matched on the composer name.
Known future marketplaces are rows with `"status": "no-orders-yet"`: the
checks apply to them as soon as their code has `keep_on_edit`, and order-view
lists their panel once they are `active` (live orders in a shop).

- `marketplaces[]`: `code` (lowercase, used in the handle and block names),
  `name` (panel title), `composer`, `repository`, `status` (`active` or
  `no-orders-yet`), `ships` (`marketplace`, `per-order`, `shop`),
  `panel_block` (`dlabsit_<code>_order_panel`), `actions` (the module's action
  codes, may be empty), `state_guard` (true when the controllers check the state
  server-side). `actions` and `state_guard` are the record for review; CI does
  not compare them with the code.
- `couriers[]`: `code`, `name`, `composer`, `repository`, `blocks` (its
  order-page block names, in display order). The order of the rows is the order
  of the courier panels in the left column.
- `not_couriers[]`: `composer`, `repository`, `reason`.
- `order_view`: the composer name of the module that arranges the left column.

**A new module:** add its row to `order-page.json` here first, run
`php standards/order-page-table.php --write` to regenerate the tables below,
open a pull request; then build the module. A new courier also needs its blocks
in order-view's list. `ci/test.sh` fails when the tables and the JSON differ.

## CI checks (`ci/check.sh`, `check_order_page`)

Run in every module's CI. Each message starts with `[check N]`, names the file
and says what to do. A module that is neither a marketplace, a courier nor
order-view is skipped. The check fails when:

1. a marketplace module (marker above) has no row in `order-page.json`;
2. its observer (`Observer/AddOrderPanelHandle.php`, registered on
   `layout_load_before`, adding `dlabsit_<code>_order_view`), its layout handle
   file, or its panel block, class or template (names above) is missing, or the
   block is not directly in container `left` with `after="sales_order_tabs"`;
3. `ships` is `marketplace`/`per-order` but the module never adds
   `dlabsit_order_marketplace_ships` (a quoted string in its PHP, or
   `<update handle="..."/>` in a layout), or `ships` is `shop` and it does;
4. any layout, PHP or template file of a marketplace module names (removes,
   moves, renders) a block that belongs to a courier in the schema;
5. a marketplace module calls `addButton` in a plugin on
   `Magento\Sales\Block\Adminhtml\Order\View`;
6. a `<form` in `view/adminhtml/templates/order/*.phtml` of a marketplace
   module lacks `method="post"` or the form key (an input `name="form_key"`,
   or `$block->getBlockHtml('formkey')`);
7. a courier module (marker above) has no row in `couriers` or `not_couriers`,
   or its `dlabsit_order_marketplace_ships.xml` does not remove exactly its
   `blocks`, or the blocks on its `sales_order_view.xml` differ from `blocks`;
8. in dlabsit/magento2-order-view the panel list differs from the schema
   (active marketplace panels first, alphabetical, then the courier blocks).

A malformed `order-page.json` fails the check in every module it applies to.
The check is fatal (`run` in `check.sh`) since 2026-12-13, when every module
complied; it landed as a warning first.

Not checked by CI, so part of every review: the observer's condition (only
`sales_order_view`, only this marketplace's orders), the order of the panel
content, which actions show per state, and the controllers (POST, own ACL
resource, server-side state guard).

<!-- BEGIN generated from order-page.json: php standards/order-page-table.php --write -->

### Marketplaces

| Code | Name | Composer name | Status | Ships | Panel block | Actions | State guard |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `bol` | bol.com | `dlabsit/magento2-bol-marketplace` | no-orders-yet | shop | `dlabsit_bol_order_panel` | - | no |
| `ebay` | eBay | `dlabsit/module-ebay` | active | shop | `dlabsit_ebay_order_panel` | `retry` | yes |
| `emag` | eMAG | `dlabsit/module-emag-marketplace` | active | marketplace | `dlabsit_emag_order_panel` | `awb` | yes |
| `marktplaats` | Marktplaats | `dlabsit/magento2-marktplaats` | no-orders-yet | shop | `dlabsit_marktplaats_order_panel` | - | no |
| `shopflix` | Shopflix | `dlabsit/magento2-shopflix-marketplace` | active | marketplace | `dlabsit_shopflix_order_panel` | `accept`, `reject`, `voucher`, `print`, `cancelvoucher`, `invoice`, `manifest` | yes |
| `skroutz` | Skroutz | `dlabsit/module-skroutz-marketplace` | active | marketplace | `dlabsit_skroutz_order_panel` | `accept`, `voucher`, `setReady` | yes |
| `tiktok` | TikTok Shop | `dlabsit/magento2-tiktok-marketplace` | active | per-order | `dlabsit_tiktok_order_panel` | `fetch` | yes |
| `trendyol` | Trendyol | `dlabsit/module-trendyol-marketplace` | active | per-order | `dlabsit_trendyol_order_panel` | `label`, `unsupplied` | yes |

### Couriers

| Code | Name | Composer name | Blocks (display order) |
| --- | --- | --- | --- |
| `couriercenter` | Courier Center | `dlabsit/module-courier-center` | `dlabsit_couriercenter_order_panel` |
| `eltacourier` | ELTA Courier | `dlabsit/module-elta-courier` | `dlabsit_eltacourier_order` |
| `boxnow` | BOX NOW | `dlabsit/magento2-boxnow` | `dlabsit_boxnow_order`, `dlabsit_boxnow_manual` |
| `dlabsitsendcloud` | Sendcloud | `dlabsit/magento2-sendcloud` | `dlabsit_sendcloud_order_panel` |

### Not couriers (carrier and order-page block, but no parcel booking)

| Composer name | Why not a courier |
| --- | --- |
| `dlabsit/magento2-cod-pickup` | Store pickup carrier; its order-page blocks (COD fee, COD block, parcel back) book no parcel. |

### Left column of `dlabsit/magento2-order-view` (rule 4)

The panel list, in this order (active marketplaces alphabetical, then the couriers):

1. `dlabsit_ebay_order_panel`
2. `dlabsit_emag_order_panel`
3. `dlabsit_shopflix_order_panel`
4. `dlabsit_skroutz_order_panel`
5. `dlabsit_tiktok_order_panel`
6. `dlabsit_trendyol_order_panel`
7. `dlabsit_couriercenter_order_panel`
8. `dlabsit_eltacourier_order`
9. `dlabsit_boxnow_order`
10. `dlabsit_boxnow_manual`
11. `dlabsit_sendcloud_order_panel`

<!-- END generated from order-page.json -->
