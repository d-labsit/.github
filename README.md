# d-labsit/.github

Shared tooling for the D-Labs IT Magento 2 modules in this organization.

| Path | What |
|---|---|
| `AGENTS.md` | The rules every module follows. Each module copies the block between the markers into its own `AGENTS.md`; `CLAUDE.md` imports it with `@AGENTS.md`. Below the block: maintainer conventions (versions, Core constraint, PHP, tests) that are not copied. |
| `ci/check.sh` | The quality gate: composer.json, PHP syntax, phpcs (Magento2, errors), XML, i18n completeness, AGENTS.md drift, convention checks (see below), plus phpstan/phpunit. |
| `ci/merge-guard.sh` | Runs on every push to `main`: warns (failed run + issue for D-Labs) when a commit reached `main` without a pull request, green CI or a D-Labs review. See `AGENTS.md`, Merge guard. |
| `CONTRIBUTING.md`, `pull_request_template.md` | How to contribute to a module, and the checklist every pull request shows. GitHub uses them for every module in the organization without its own. |
| `ci/module-run.sh` | Default phpstan/phpunit run for a module that ships `composer.ci.json` but no `dev/ci/run.sh`. |
| `standards/` | Standards that span several modules, each with a machine-readable schema `check.sh` reads. `ORDER-PAGE.md` + `order-page.json`: marketplace and courier panels on the admin order page (see below). `ORDER-STATUS.md` + `order-status.json`: only Order Flow decides the status of an order, other modules report with fixed messages. `supplier-lists.json`: which modules must hold `docs/supplier.json`, the limits and codes of their outside party with source and date (the format is above `check_supplier_list`). |
| `ci/test.sh` | Self-test of the checks that have fixtures (order page, order status, supplier list, text cut off); `.github/workflows/ci-selftest.yml` runs it on every change to `ci/` or `standards/`. |
| `.github/workflows/module-ci.yml` | Reusable workflow that runs `ci/check.sh` on the self-hosted `ci-pr` org runner. |
| `templates/` | The `ci.yml` and `CLAUDE.md` every module carries, and `composer-dev.json`: the `require-dev` set (the same as `dlabsit/module-core`). `dependabot.yml`: the D-Labs standard for dependency updates in every repo (see below). `LICENSE-proprietary.md`: the licence of every paid module, copied verbatim (every module is paid, #1151); CI checks it (article 11 of the D-Labs IT general terms). |
| `SECURITY.md` | Org-wide security policy; GitHub shows it for every repository without its own. |
| `lint/` | Front-end lint for the webshops (mistlampen.nl, maxprohair.gr, chicret.gr): stylelint on theme/module CSS, html-validate on CMS and blog content. See below. |

Run the checks locally from a module root (inside a Magento dev container):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/d-labsit/.github/main/ci/check.sh)
```

Changing a rule: edit `AGENTS.md` here, then update the block in every module
(CI on each module fails until its copy matches).

## Dependency updates (Dependabot)

`templates/dependabot.yml` is the standard for every D-Labs repo, in both
`d-labsit` and `dlabsnl` (Vikunja #981): weekly on Wednesday (#1058), minor + patch grouped per
ecosystem, every major its own PR, 7-day cooldown, no labels. Dependabot alerts
and security updates are switched on for every repo; security fixes come
immediately, outside the weekly batch.

- **Module repos get no `dependabot.yml`.** A module has a `composer.json`
  without a lock and a `ci.yml` that only calls `module-ci.yml@main`, so there is
  nothing to pin. The actions those modules run are updated here, by this
  repo's own `.github/dependabot.yml`.
- **`lint/`** is updated by the same file. A lint major can add rules: before
  merging, the PR must pass `lint-selftest` and `frontend.sh` must stay clean on
  mistlampen.nl, maxprohair.gr and chicret.gr (run it there, old next to new).
- **Private Composer registries** (the Magento shops) need a `registries:` block
  and Dependabot secrets, otherwise the update job fails with "egress not
  allowlisted" and opens no PR at all.

## Front-end lint for the webshops (`lint/`)

Not for the modules (they hold a handful of CSS/JS files, `check.sh` covers them):
for the three Hyvä webshops, where the theme CSS and the CMS/blog content live
(Baycan 2026-11-05, Vikunja #48). Each shop's PR checks run it on the `ci-pr` runner:

```yaml
      - uses: actions/checkout@v4
        with: { repository: d-labsit/.github, path: .dlabsit-ci }
      - run: bash .dlabsit-ci/lint/frontend.sh
```

- **Errors only**, no style opinions: `stylelint-config-recommended` (syntax errors,
  unknown properties/values/units, duplicates, deprecated properties) with Tailwind v4
  syntax allowed; `html-validate:standard` on CMS pages, blocks and blog posts.
- **Every tracked file**, every run (seconds): an old mistake fails the next PR of any
  file, so the shops start clean and stay clean.
- **Skipped on purpose:** build output (`*/generated/*`, `web/css/styles.css`) and mail
  templates (`*/email/*`: split header/footer fragments, table attributes mail clients need).
  Magento directives (`{{store url="x"}}`) are blanked before HTML validation.
- **Tools pinned** in `lint/package-lock.json`, installed with `npm ci` once per lockfile
  into `~/.cache/dlabsit-frontend-lint/` (ci-pr has `npm` from workloads-ansible).
- **Self-test:** `bash lint/test.sh` (good shop passes, bad CSS/HTML fails with the right
  rule); `.github/workflows/lint-selftest.yml` runs it on every change to `lint/`.

Run it locally from a shop's repo root (Node 20+, npm):

```bash
git clone -q --depth 1 https://github.com/d-labsit/.github /tmp/dlabsit-ci && bash /tmp/dlabsit-ci/lint/frontend.sh
```

## phpstan and phpunit in CI

`check.sh` runs, in this order of preference:

1. the module's own `dev/ci/run.sh` (special needs, e.g. `magento2-eu-vat-vies`);
2. `ci/module-run.sh` when the module has `composer.ci.json` and `Test/Unit` or a
   phpstan/phpunit config: `composer install` from `composer.ci.json`, then
   `vendor/bin/phpstan analyse` (when `phpstan.neon[.dist]` exists) and
   `vendor/bin/phpunit` (its config file, or `Test/Unit`). phpstan runs through
   a small wrapper config that keeps its cache inside the checkout and adds
   `bitexpert/phpstan-magento` (Magento's generated factories) when that is in
   `composer.ci.json` and the module's config does not include it yet.

`composer.ci.json` takes `magento/*` from the public Mage-OS mirror, because
repo.magento.com needs credentials the runner does not have. Copy the one from
`magento2-webp` and adjust the package list and the autoload namespace. A
module with tests but neither file gets the warning "tests not run in CI".

## Convention checks (strict since 2026-10-31)

`check.sh` also checks the conventions below. CI runs with
`DLABSIT_CI_STRICT=1` (`.github/workflows/module-ci.yml`), so they fail the
pull request; locally, without that variable, they only warn. A justified
exception is marked in the code (`// phpcs:ignore <Sniff> -- <reason>`,
`// adobe-tg: <reason>`), never by switching strict mode off.

- `etc/db_schema.xml` without `etc/db_schema_whitelist.json`
- a `version` field in `composer.json` (the tag `vX.Y.Z` is the version)
- `dlabsit/module-core` constraint `*`, or `>=` without an upper bound (use `^1.2`)
- an own `<tab id="...">` in `system.xml` instead of Core's `dlabsit` tab
- admin config (`system.xml`) in a module that requires Core, without a menu
  item under `Dlabsit_Core::dlabsit` in `etc/adminhtml/menu.xml`
- no menu heading `Dlabsit_<Name>::dlabsit_menu` (the module's pages and Configuration
  under one heading, see `AGENTS.md`)
- a module that requires Core but is not registered with Core's
  `ModuleRegistry`, a registration whose `composer_name` differs from
  `composer.json`, that still sets `version`, or whose `config_section` is not
  in `system.xml`
- `ObjectManager::getInstance()` outside `Test/` and `dev/`
- `setup_version` in `etc/module.xml`
- `__()` in the code but no `i18n/*.csv` besides `en_US`
- unit tests or a phpstan/phpunit config that CI does not run
- no phpstan config, or a level below 6 (language packs and modules without PHP
  are skipped)
- Magento2 coding-standard warnings of severity 7 and up outside `Test/` and
  `dev/` (escaping, discouraged functions, empty catch blocks, performance);
  docblock and line-length warnings (severity 6 and lower) are not checked
- Adobe Technical Guidelines (see `AGENTS.md`, Magento architecture): session
  or cookie injected in a block, view model, model, plugin or observer; an
  around plugin without a reason; a `Helper` class; a GET action that saves or
  deletes. A justified exception carries `// adobe-tg: <reason>` on the spot

## Order page standard (marketplaces and couriers)

Every marketplace and courier module follows `standards/ORDER-PAGE.md`
(Vikunja #921): one panel per marketplace in the left column of the admin order
page, its actions as POST forms in that panel (never toolbar buttons), and
courier panels that hide themselves on orders the marketplace ships (layout
handle `dlabsit_order_marketplace_ships`). `standards/order-page.json` lists
every such module; `check.sh` (`check_order_page`) checks a module against its
row, and fails a marketplace or courier module that has no row.

- A new marketplace or courier module: add its row to `order-page.json` first,
  then `php standards/order-page-table.php --write` (the table in
  `ORDER-PAGE.md` is generated from the JSON; `ci/test.sh` compares them).
- The check reads the JSON next to the script (`MODULE_CI_DIR` in CI) and
  falls back to the copy on `main` when `check.sh` runs through `curl`.
- It is fatal (`run`) since 2026-12-13: every module complied that day.

## Order status standard

Only `dlabsit/magento2-order-flow` decides the status of an order; every other module reports what happened with one of
the messages in `standards/order-status.json` (`standards/ORDER-STATUS.md`, Vikunja #1372). `check_order_status` warns
for now; it becomes fatal (`run`) once the 2.0.0 versions of the marketplace and courier modules are on `main`.

## Pinning the workflow (proposal, not done)

`templates/ci.yml` calls `module-ci.yml@main`, and `module-ci.yml` checks out
this repository's default branch for `ci/check.sh`, so a bad push here breaks
CI in every module at once. Pinning only helps with a tag, and this repository
has none yet. When D-Labs decides to pin:

1. tag a known-good commit here (`v1`, moved forward deliberately);
2. give the checkout of `d-labsit/.github` in `module-ci.yml` the same `ref:`,
   otherwise the workflow is pinned but the script is not;
3. change `@main` to `@v1` in `templates/ci.yml` and in every module's
   `.github/workflows/ci.yml`.

Until then `@main` is a deliberate choice: one place to change. That is only
safe while every change here goes through a pull request (agreed, not enforced:
no branch protection on the current plan).

The runner is managed in `dlabsnl/ansible` (`workloads-ansible`, `roles/actions_runner`,
`ci-pr-d-labsit`). This repository is public so the two public modules can call
the workflow too; it holds no secrets.
