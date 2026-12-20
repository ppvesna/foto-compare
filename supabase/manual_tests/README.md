# Supabase access smoke tests

`access_metadata_smoke_test.sql` is the legacy fallback test for protected Supabase
`app_metadata`. The primary organization flow now uses migrations `006–011` and the
steps in `ORGANIZATION_V2_TEST_PLAN.md`. Never apply `005_access_control.sql`; it
contains the obsolete role model.

Migration `012` and the later customer-sharing boundary are validated separately
through `CUSTOMER_WORKFLOW_V1_TEST_PLAN.md`. Do not treat customer or job isolation as
production-ready until that plan and publication/revocation checks pass.

`daily_check_usage_smoke_test.sql` validates migration `025` against an existing
job-scoped cloud protocol. It performs one increment, repeats the same protocol ID to
verify idempotency, and rolls the whole transaction back.

## Pro and Enterprise connectors (2026-12-07)

- `pro_equal_groups_smoke.sql` — migration 049, equal Pro membership, own plan,
  removed-creator access, Enterprise organization creation boundary.
- `enterprise_connections_smoke.sql` — migration 050, Vault isolation, health
  signatures, role/job scope, disabled writes and per-author file ownership.

Both scripts create synthetic users inside a transaction and finish with
ROLLBACK. Run against the matching applied migration as a database administrator;
never remove the transaction boundaries or substitute real credentials.

- `personal_entitlement_smoke.sql` — migration 051, personal Pro independent of
  assignment-table visibility, overrides, corporate-plan isolation and authentication.
  Uses synthetic users and ROLLBACK as above.

- `pro_file_recipients_smoke.sql` — migrations 052–053, explicit opt-in cloud
  sharing contact, no disclosure of private Auth email, current-group membership
  and removed-member/anonymous isolation. Synthetic users and ROLLBACK.

## Preparation

1. Create a dedicated user in Supabase Authentication or register it through Trimatrix.
2. Confirm the user can sign in normally.
3. In Trimatrix `Settings -> Access`, disable `Local test mode`.
4. Open `access_metadata_smoke_test.sql` in Supabase SQL Editor.
5. Replace `CHANGE_ME@example.com` in the apply block and its verification query.

The script refuses to overwrite a user who already has access metadata.

## First scenario

Keep these values in the script:

```text
target_plan = pro
target_role = customer
```

Run the apply block and verification query. When migration `009` is installed, use
`Refresh rights from server`; old installations may still require a full sign-out and
sign-in to refresh JWT metadata.

Expected result in `Settings -> Access`:

| Field | Expected value |
| --- | --- |
| Plan | Pro |
| Role | Customer |
| Run inspections | Denied |
| View protocols | Allowed |
| Comment | Allowed |
| Manage members | Denied |
| Manage billing | Denied |

The plan may include the comparison capability, but the customer role must still block
the comparison workflow. Effective access is the intersection of plan and role.

## Additional scenarios

After cleanup, repeat the test with another dedicated account or a changed role:

| Role | Main expectation |
| --- | --- |
| `employee` | Inspection allowed; members and billing denied |
| `admin` | Jobs and members allowed; billing and ownership denied |
| `owner` | All organization permissions allowed |

Per-job employee/customer isolation has domain tests and a prepared server migration.
It is not a remote security guarantee until migration `012` is installed and its RLS
tests pass.

## Current verified checkpoint

The configured test environment supports the current organization, invitation,
customer/job, Storage, cloud-protocol, secure-chat, and test-billing flows. Owner,
administrator, employee, and two customer-representative accounts have passed the
current role flow. Customer publication, revocation, preserved work-chat history, and
Realtime messaging and foreign-work isolation have passed with two customer fixtures.
The transactional daily-usage smoke test passed on 2026-09-12. Before production,
verify the actual remote migration ledger.

## Cleanup

Uncomment the cleanup block, replace its email, and run it. The block removes access
metadata only when the fixed smoke-test organization ID is still present. Sign out and
sign in again after cleanup.
