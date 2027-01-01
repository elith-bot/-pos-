# Moon POS cloud platform foundation

## Product shape

Moon POS will serve multiple customer accounts. An account can own several stores, but each store has its own cashier context and URL. A cashier URL opens exactly one store; it never combines products, orders, staff, or reports from another store.

Use routes shaped like `/<account-username>/<store-slug>/pos` and `/<account-username>/<store-slug>/menu`. Account usernames are globally unique. Store slugs are unique within an account, so two different accounts may use the same store slug. Reserve platform routes such as `/admin`, `/signup`, `/login`, `/dashboard`, and `/downloads`.

Printed QR links should remain valid after a store display-name change. Keep the account username and store slug stable after publishing; if either must change, preserve an old-route alias and redirect it to the current store URL.

## Applications and trust boundaries

- **Moon Admin** is the private platform operator console. It manages customer accounts, stores, activation requests, subscription state, and releases.
- **Customer portal** lets a customer register, manage their account and stores, and submit activation or plan requests. A new store stays unavailable to public ordering until its owner enables it and any required approval is complete.
- **Store cashier and menu** resolve one store from the URL, then serve only that store's catalog, staff, sales, tables, settings, and orders.
- Platform administrators and store employees are separate identities and permission sets. A store owner can administer only stores belonging to their account. Employee roles remain scoped to one store.

The cloud API must derive the account and store from an authenticated session and resolved route, then enforce that scope on every query and mutation. Client-supplied IDs alone are never authorization.

## Data ownership

The cloud platform uses MySQL for accounts, stores, memberships, activation requests, subscription entitlements, and cloud-store business data. Add explicit foreign keys and unique constraints for account usernames, `(account_id, store_slug)`, memberships, and external request IDs.

The installed Windows cashier keeps its local SQLite database and continues to work offline. Do not point a local installation at the cloud MySQL database. The cloud cashier is one store per URL and one store per server-side context.

Keep the existing single-store SQLite application working while the cloud data model is introduced. The current startup schema setup includes handwritten `ALTER TABLE` statements and SQLite-specific assumptions, so cloud schema evolution needs versioned migrations and MySQL-specific compatibility review; setting `DATABASE_TYPE=mysql` on the existing application is not a safe multi-tenant deployment plan.

## Offline and branch synchronization

Treat a cloud store as the root of its terminal tree. Each local cashier/branch has a stable terminal ID and an explicit parent terminal. A customer may connect multiple terminals to that store, but a terminal cannot sync across stores.

Use an authenticated, durable change outbox for local-to-cloud writes. Every event needs a stable idempotency key, store ID, terminal ID, creation time, and schema version. Cloud acknowledgements allow safe retries after outages. Sales and payments are append-only facts; catalog and settings changes use version checks and an explicit conflict result. Define deletion/tombstone and retry behavior before enabling two-way sync. The existing snapshot replication can help bootstrap data, but it is not by itself the long-term conflict-safe sync protocol.

## Activation and subscriptions

Keep activation states explicit: requested, under review, approved, rejected, suspended, and expired. Entitlements determine which services a store can use. Offline Windows activations should continue to use signed, time-bounded credentials so a temporary network outage does not disable a licensed local cashier. Do not store signing keys in Git or in a public client.

## Railway deployment shape

Start with a deployable application service and a private Railway MySQL service. Configure secrets and database connection values through Railway variables. Add a health endpoint and production WSGI command; the current repository Dockerfile installs Flutter and ends in `/bin/bash`, so it cannot serve production traffic as-is. Keep separate environments for development and production, and do not copy local customer databases into the cloud service.

Use Railway's temporary domain for initial smoke checks. Attach `moonpos.com` after DNS ownership and the production environment are verified. Database creation and deployment should happen only after the cloud service can start, its migrations are reviewed, and resource usage is visible.

## Delivery sequence

1. Establish the cloud application entrypoint, environment configuration, health check, and versioned MySQL migrations without changing local SQLite behavior.
2. Add platform accounts, login, account ownership, stores, and strict store-scoped API access.
3. Add Moon Admin and the customer portal flows for creating accounts/stores and reviewing activation requests.
4. Add subscription entitlements and connect store activation to existing offline license issuance.
5. Serve one cashier and one public menu per store URL; preserve stable QR routes.
6. Implement and validate durable offline/branch sync, then connect local terminals to their cloud store.

## Decisions to confirm before production

- Use Railway's generated domain for the first deployment; use `moonpos.com` when its DNS is available.
- The first subscription release records plans and manual approval/renewal. Add payment processing only after selecting a provider and confirming the required workflow.
- Keep account usernames and public store slugs stable once customers have shared their links; route aliases cover an approved rename.
