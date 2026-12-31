data "aws_caller_identity" "current" {}

check "platform_account" {
  assert {
    condition     = data.aws_caller_identity.current.account_id == var.platform_account_id
    error_message = "Refusing to manage platform DNS roles from an unexpected AWS account."
  }
}

# The parent zone is a pre-existing platform asset. Reference it by data source
# only: Terraform must never create, replace, or delete it.
data "aws_route53_zone" "heywegner" {
  name         = var.parent_domain_name
  private_zone = false
}

locals {
  normalized_parent_name = lower(trimsuffix(var.parent_domain_name, "."))
  parent_zone_arn        = data.aws_route53_zone.heywegner.arn
  reserved_record_names  = sort([for label in var.reserved_labels : "${lower(label)}.${local.normalized_parent_name}"])
  tenant_registry = {
    for tenant_id, tenant in var.tenants : tenant_id => {
      role_name             = "family-paas-${tenant_id}-dns"
      workload_account_id   = tenant.workload_account_id
      trusted_principal_arn = "arn:aws:iam::${tenant.workload_account_id}:root"
    }
  }
  tenant_trust_policies = {
    for tenant_id, tenant in local.tenant_registry : tenant_id => {
      Version = "2012-10-17"
      Statement = [
        {
          Sid       = "TrustedTenantWorkloadAccount"
          Effect    = "Allow"
          Action    = "sts:AssumeRole"
          Principal = { AWS = tenant.trusted_principal_arn }
        }
      ]
    }
  }
  tenant_dns_policies = {
    for tenant_id, tenant in local.tenant_registry : tenant_id => {
      Version = "2012-10-17"
      Statement = concat(
        [
          {
            Sid      = "DelegateTenantNamespaceRecords"
            Effect   = "Allow"
            Action   = "route53:ChangeResourceRecordSets"
            Resource = local.parent_zone_arn
            Condition = {
              "ForAllValues:StringLike" = {
                "route53:ChangeResourceRecordSetsNormalizedRecordNames" = ["*.${local.normalized_parent_name}"]
              }
              "ForAllValues:StringEquals" = {
                "route53:ChangeResourceRecordSetsRecordTypes" = ["NS"]
                "route53:ChangeResourceRecordSetsActions"     = ["CREATE", "UPSERT", "DELETE"]
              }
            }
          },
          {
            Sid      = "ReadParentZone"
            Effect   = "Allow"
            Action   = ["route53:ListResourceRecordSets", "route53:GetHostedZone"]
            Resource = local.parent_zone_arn
          },
          {
            Sid      = "ReadChangeStatus"
            Effect   = "Allow"
            Action   = ["route53:GetChange"]
            Resource = "arn:aws:route53:::change/*"
          },
        ],
        [
          {
            Sid      = "DenyMultiLabelNames"
            Effect   = "Deny"
            Action   = "route53:ChangeResourceRecordSets"
            Resource = local.parent_zone_arn
            Condition = {
              "ForAnyValue:StringLike" = {
                "route53:ChangeResourceRecordSetsNormalizedRecordNames" = ["*.*.${local.normalized_parent_name}"]
              }
            }
          },
        ],
        length(local.reserved_record_names) > 0 ? [
          {
            Sid      = "DenyPlatformReservedNames"
            Effect   = "Deny"
            Action   = "route53:ChangeResourceRecordSets"
            Resource = local.parent_zone_arn
            Condition = {
              "ForAnyValue:StringEquals" = {
                "route53:ChangeResourceRecordSetsNormalizedRecordNames" = local.reserved_record_names
              }
            }
          },
        ] : []
      )
    }
  }
}

resource "aws_iam_role" "tenant_dns" {
  for_each = local.tenant_registry

  name        = each.value.role_name
  description = "Family-PaaS ${each.key} Route 53 NS delegation role for ${local.normalized_parent_name}"

  assume_role_policy = jsonencode(local.tenant_trust_policies[each.key])
}

resource "aws_iam_role_policy" "tenant_dns" {
  for_each = local.tenant_registry

  name   = "tenant-namespace-delegation"
  role   = aws_iam_role.tenant_dns[each.key].id
  policy = jsonencode(local.tenant_dns_policies[each.key])
}
