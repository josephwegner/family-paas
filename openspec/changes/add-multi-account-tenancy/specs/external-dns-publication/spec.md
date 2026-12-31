## ADDED Requirements

### Requirement: Two DNS models
Family-PaaS SHALL leave `joewegner.com` at its existing external DNS provider and SHALL treat the shared `heywegner.com` parent hosted zone in the platform account as a pre-existing platform asset referenced by data source only. The platform SHALL NOT create, replace, or delete the parent hosted zone and SHALL NOT hold per-application or per-site records in it. Tenants SHALL delegate namespaces under `*.heywegner.com` through a scoped per-tenant Route 53 role and SHALL create and manage their delegated hosted zones in their own workload accounts.

#### Scenario: Tenant deploys without a custom domain
- **WHEN** a tenant deploys an application without platform-owner DNS action
- **THEN** the application remains available through its default CloudFront hostname

#### Scenario: External-provider domain is used
- **WHEN** an application uses a hostname under `joewegner.com`
- **THEN** records remain owner-mediated at the external DNS provider and no Route 53 zone or record is created for it

#### Scenario: Tenant claims a namespace under the shared domain
- **WHEN** a tenant creates a hosted zone `<label>.heywegner.com` in its workload account and assumes its `family-paas-<tenant>-dns` role
- **THEN** the role permits only NS delegation changes for normalized record names under `*.heywegner.com` in the parent zone and denies platform-reserved names

### Requirement: Scoped tenant namespace delegation
Each tenant workload account SHALL have one `family-paas-<tenant>-dns` role in the platform account trusted only to that tenant's workload account. The role SHALL allow `route53:ChangeResourceRecordSets` on the parent hosted zone only for normalized record names matching `*.heywegner.com`, record type `NS`, and actions `CREATE`, `UPSERT`, and `DELETE`; SHALL allow `route53:ListResourceRecordSets` and `route53:GetHostedZone` on the parent zone and `route53:GetChange` on `change/*`; and SHALL explicitly deny record changes for platform-reserved names and for multi-label names beneath the parent domain (`*.*.heywegner.com`, such as `a.b.heywegner.com` or `mcp.sites.heywegner.com`), keeping delegations single-label. The role SHALL NOT allow hosted-zone creation or deletion, apex changes, other record types, or changes to any other hosted zone.

#### Scenario: Tenant re-delegates or releases a namespace
- **WHEN** the tenant writes an `UPSERT` or `DELETE` for its NS delegation record in the parent zone
- **THEN** the delegation role permits the change

#### Scenario: Tenant attempts a non-delegation change
- **WHEN** the tenant attempts an `A`, `AAAA`, `CNAME`, `TXT`, or `MX` change, an apex change, a reserved-name change, or a change in another hosted zone
- **THEN** AWS denies the request

#### Scenario: Tenant attempts a multi-label delegation
- **WHEN** a tenant attempts an NS record change for `a.b.heywegner.com` or for a host inside another tenant's namespace such as `mcp.sites.heywegner.com`
- **THEN** AWS denies the request because it matches the multi-label deny condition

#### Scenario: Another tenant delegates a namespace
- **WHEN** a tenant writes an NS delegation for an unclaimed or another tenant's single-label name under `*.heywegner.com`
- **THEN** the delegation role permits the change; cross-tenant overwrite and delete are accepted for the shared family domain, with per-tenant role names providing CloudTrail attribution

#### Scenario: Agent role requests DNS access
- **WHEN** an application MCP or agent role does not explicitly receive DNS permissions from its tenant
- **THEN** it has no Route 53 permissions and cannot assume the tenant's delegation role

### Requirement: Wildcard hosting within a delegated namespace
A delegated namespace SHALL support one wildcard DNS record and one wildcard ACM certificate covering a single label beneath the namespace so per-application hosts require no DNS, ACM, or CloudFront alias changes and service hosts covered by the wildcard need no separate record.

#### Scenario: Application host is created under a wildcard namespace
- **WHEN** an application is created at `<host>.<label>.heywegner.com` after the namespace wildcard record and certificate are issued
- **THEN** no Route 53, ACM, or CloudFront alias change is needed for that host

### Requirement: Workload-local certificate
Each custom-domain application SHALL use a non-exportable ACM public certificate in `us-east-1` owned by the same workload account as its CloudFront distribution.

#### Scenario: Tenant requests a custom domain
- **WHEN** workload Terraform requests a certificate for the configured hostname
- **THEN** Terraform outputs the DNS validation CNAME without requiring Route 53 access or waiting indefinitely for manual DNS

### Requirement: Validation is owner-mediated only at the external provider
For external-provider domains, the platform owner SHALL create ACM validation records and SHALL enable the CloudFront custom alias only after ACM reports the workload certificate as `ISSUED`. For a delegated namespace, the tenant SHALL create the validation record in its own hosted zone without platform-owner involvement.

#### Scenario: External-provider certificate is pending validation
- **WHEN** the validation CNAME has not been created or propagated at the external provider
- **THEN** CloudFront continues using its default certificate and hostname

#### Scenario: Delegated-namespace certificate is issued
- **WHEN** the NS delegation is live and the tenant creates the validation CNAME in its own zone
- **THEN** ACM issues the workload certificate and the tenant can enable the CloudFront alias without the platform owner

#### Scenario: Certificate is issued
- **WHEN** ACM reports the workload certificate as `ISSUED` and custom-domain enablement is configured
- **THEN** CloudFront uses that certificate for the configured hostname

### Requirement: Application records follow the DNS model
Terraform SHALL output the CloudFront distribution hostname. For external-provider domains, the platform owner SHALL create the external DNS CNAME or provider-supported alias after verifying that the requested name does not conflict with an existing record. For delegated namespaces, the tenant SHALL manage the wildcard alias and any other application records in its own zone.

#### Scenario: External custom hostname is published
- **WHEN** the certificate is issued and CloudFront accepts the alias
- **THEN** the platform owner points the approved external DNS name to the Terraform output

#### Scenario: Delegated namespace wildcard alias is published
- **WHEN** the certificate is issued for `*.<label>.heywegner.com`
- **THEN** the tenant creates the wildcard alias in its own hosted zone and no per-site record is required

### Requirement: Public discovery limitation is documented
Family-PaaS documentation SHALL state that AWS account isolation does not conceal public hostnames or applications from Certificate Transparency, DNS queries, passive DNS, crawlers, or users who know the URL, including wildcard hosts in delegated namespaces.

#### Scenario: Operator reviews privacy guarantees
- **WHEN** an operator reads the multi-account privacy documentation
- **THEN** the documentation distinguishes private AWS resource enumeration from public internet discoverability
