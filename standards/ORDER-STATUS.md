# Standard: who decides the status of an order

Decided by D-Labs on 2026-12-27 (Vikunja #1372). Every module used to set order statuses its own way, so "on its way" had
five names and one status had two meanings. Now one module decides: **dlabsit/magento2-order-flow**. Its README lists the
statuses and when an order gets them.

It applies to every d-labsit module; `ci/check.sh` (`check_order_status`) enforces it.

## Rule 1: a module reports, it does not decide

A courier, marketplace or payment module never sets an order status and never adds one. It dispatches a message after the
change it reports is saved:

```php
$this->eventManager->dispatch('dlabsit_order_picked_up', ['order_id' => (int) $order->getId()]);
```

| Message | Meaning |
|---|---|
| `dlabsit_order_voucher_created` | The parcel has its label. |
| `dlabsit_order_voucher_cancelled` | The label was cancelled, or could not be made for an order that is already shipped in Magento: the parcel is in the shop and needs a new one. |
| `dlabsit_order_picked_up` | The courier has the parcel. |
| `dlabsit_order_delivered` | The customer has the parcel (also after an earlier 'returned'). A marketplace always sends it, or its orders stay on Shipped. |
| `dlabsit_order_returned` | The parcel was never delivered and comes back. Not for a customer who returns a delivered order. |
| `dlabsit_order_paid_out` | Cash on delivery: the courier paid the shop in full. |
| `dlabsit_order_payout_overdue` | Cash on delivery: the courier is later with the money than agreed. |

- `order_id` is the entity id. Sending the same message again is fine: it changes nothing.
- No dependency on Order Flow is needed: in a shop without it nobody listens.
- Order Flow is told by a courier itself through Core's `DeliveryStatusProviderInterface` (a courier in the `StatusPool`
  need not send messages). A courier that reports when it collected a parcel has the key `picked_up_at` in its answer.
- A new message goes into `order-status.json`, this table and `Observer/RecordFact.php` of Order Flow.

## Rule 2: Magento keeps deciding the state

Invoice, ship, cancel and refund through Magento; the state follows. A payment method may set a state in `initialize()`,
with Magento's default status for it (`pending`, `pending_payment`, `processing`).

## Exceptions

`// order-status: <why>` on the line, or on the line above it.
