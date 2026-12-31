# DNS and certificates

Family-PaaS has two DNS models:

- **External provider:** `joewegner.com` stays at its existing external DNS
  provider (Cloudflare) and is used only by Joe's tenant. The platform owner
  creates records there; Family-PaaS does not manage the domain in AWS.
- **Platform Route 53 domain:** `heywegner.com` is the shared Family-PaaS
  domain. Its Route 53 hosted zone lives in the platform account
  (`joe-platform`) and is platform-owned. Tenants claim namespaces beneath it
  by writing NS delegations through a scoped, per-tenant role; the delegated
  zones live in the tenants' own workload accounts.

Applications work at their default CloudFront hostname without custom DNS. The
default hostname should work before any custom domain work begins.

## External provider domains (`joewegner.com`)

To add a custom hostname at the external provider:

1. Configure `domain_name` and leave `enable_custom_domain = false`.
2. Apply Terraform. It requests a non-exportable ACM certificate in the
   workload account's `us-east-1` region.
3. Read `custom_domain_validation_records` and create those CNAME records at
   the external DNS provider.
4. Wait until ACM reports `ISSUED`.
5. Confirm no other CloudFront distribution owns the hostname.
6. Set `enable_custom_domain = true` and apply Terraform again.
7. Point the external application CNAME to `custom_domain_cname_target`.
8. Keep the ACM validation CNAME so automatic renewal continues.

For a cross-account CloudFront migration, release the alias from the old
distribution and wait for it to report `Deployed`. Point public DNS to the new
distribution before adding the alias there; CloudFront rejects aliases whose
DNS still points to another distribution.

Apex domains require a provider-specific ALIAS, ANAME, or CNAME-flattening
feature.

## Platform Route 53 domain (`heywegner.com`)

The `heywegner.com` hosted zone is a pre-existing platform asset in
`joe-platform`. `terraform/domains` references it with a data source only;
Terraform must never create, replace, or delete the parent zone. The parent
zone holds the zone's own records and one NS delegation record per claimed
tenant namespace, nothing else. It never holds application or per-site records.

Each delegated namespace has its own hosted zone in the tenant's workload
account. Records inside that zone are managed by the tenant with its own
workload credentials. The parent zone delegates the namespace with an NS
record, and the parent owner cannot see or limit records inside the delegated
zone except by removing that NS record.

### Tenant namespace delegation role

`terraform/domains`, applied in the platform account with state at
`platform/domains/terraform.tfstate` in the central state bucket, creates one
role per tenant:

- **Role name:** `family-paas-<tenant>-dns`.
- **Trust:** the tenant's workload account
  (`arn:aws:iam::<workload-account-id>:root`). The account is the isolation
  boundary; this works with switch-role sessions while IAM Identity Center is
  off. Once Identity Center is on, the tenant permission set can assume the
  role through the tenant's `platform_role_arns` list.
- **Allowed:** `route53:ChangeResourceRecordSets` on the parent hosted zone for
  normalized record names matching `*.heywegner.com`, record type `NS`, and
  actions `CREATE`, `UPSERT`, and `DELETE`. Also `route53:ListResourceRecordSets`
  and `route53:GetHostedZone` on the parent zone (Terraform's `aws_route53_record`
  reads the hosted zone during create/read), plus `route53:GetChange` on
  `change/*` to wait for `INSYNC`.
- **Denied:** record changes for platform-reserved names (`www`, `api`, `admin`,
  `mail` by default, configured in `terraform/domains`) and for any multi-label
  name under the parent (`*.*.heywegner.com`). Names can hold record sets of
  several types, so the reserved-name `Deny` stops a tenant NS record from
  sitting next to a platform-owned record; the multi-label `Deny` prevents
  deeper names such as `a.b.heywegner.com` or `mcp.sites.heywegner.com`
  (which would be a zone cut inside another tenant's namespace).
- **Not allowed:** hosted-zone creation or deletion, apex changes, other record
  types (`A`, `AAAA`, `CNAME`, `TXT`, `MX`), or any other hosted zone.

Any tenant with a role can also `UPSERT` or `DELETE` another tenant's
single-label NS delegation under `*.heywegner.com`. This cross-tenant clobbering
is accepted for the shared family domain: there are only a few family users and
these domains are for one-off and test applications. Per-tenant role names give
CloudTrail attribution in the platform account, the reserved-name `Deny`
protects platform-owned names, and the platform operator can restore a
delegation from the child zone's current name servers.

Delegations are single-label only. IAM's `*` spans dots, so the allow condition
alone would also match a deeper name such as `a.b.heywegner.com`. Without the
multi-label deny, a tenant could put an NS record for
`mcp.sites.heywegner.com` in the parent zone; that record is a zone cut, so
resolvers would follow it instead of `sites.heywegner.com` and the host could be
taken over without touching the child zone (`*.sites.heywegner.com` does not
help). `DenyMultiLabelNames` rejects any normalized name matching
`*.*.heywegner.com`, which also covers names such as `foo.www.heywegner.com`.

### Claiming, re-delegating, and releasing a namespace

No platform-admin step is required after the role exists:

1. Create a Route 53 hosted zone `<label>.heywegner.com` in the tenant's
   workload account and read its four name servers. Route 53 hosted-zone and
   record actions are in the workload permission set and are scoped by the
   account.
2. Assume `family-paas-<tenant>-dns` in the platform account (a named profile,
   or a Terraform provider alias with `assume_role`) and write the delegation
   in the parent zone using `parent_zone_id` from `terraform/domains`:
   - name: `<label>.heywegner.com`
   - type: `NS`
   - TTL: `172800`
   - value: the four name servers from the child zone
   Terraform's `aws_route53_record` handles the lifecycle: a new record uses
   `CREATE`, an update uses `UPSERT`, and destroy uses `DELETE`. A single
   `aws route53 change-resource-record-sets` batch works too.
3. Add every application record inside the tenant's own zone: wildcard
   records, aliases to the shared CloudFront distribution, the `us-east-1` ACM
   validation CNAME, and anything else the namespace needs. Keep the validation
   CNAME so automatic certificate renewal continues.
4. To re-delegate after rebuilding the child zone, `UPSERT` the NS record with
   the new name servers. To release the label, `DELETE` the NS record.
5. To wait for propagation, use the change ID with `route53:GetChange`.

Taken labels are visible in the parent zone with `ListResourceRecordSets` or
`dig`. The parent zone is the registry; there is no separate claims table. The
reserved labels are configuration in `terraform/domains` and must stay in sync
with any platform-owned records.

### Wildcard hosting inside a namespace

A namespace that hosts many small applications can bootstrap once and avoid
DNS work per application:

- Create one wildcard record `*.<label>.heywegner.com` (an alias to the shared
  CloudFront distribution) and one wildcard ACM certificate in `us-east-1`
  (`*.<label>.heywegner.com`), validated with a CNAME in the tenant's zone.
- Per application host `<host>.<label>.heywegner.com`: no DNS, ACM, or
  CloudFront alias change. The edge maps the host to the application, for
  example with a viewer-request CloudFront Function and a slug map.
- A service host such as `mcp.<label>.heywegner.com` is covered by the same
  wildcard record and certificate. It needs no separate record unless a
  distinct target such as an API Gateway custom domain is used.
- Agent and control-plane roles get no Route 53 permission and cannot assume
  the DNS delegation role unless the tenant deliberately grants it in its own
  account.
- Bootstrap order matters: child zone, NS delegation (wait for `INSYNC`), ACM
  validation and issuance, then enable the CloudFront alias.

The wildcard covers exactly one label beneath the namespace and not the apex.
Wildcard hosts are still public in DNS and Certificate Transparency logs.

## Public discoverability

AWS account isolation does not conceal public hostnames or applications.
Public hostnames remain discoverable through DNS, Certificate Transparency
logs, passive DNS, crawlers, and direct sharing.
