mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_route53_zone" {
    defaults = {
      arn          = "arn:aws:route53:::hostedzone/Z0123456789ABCDEFGHIJ"
      zone_id      = "Z0123456789ABCDEFGHIJ"
      name         = "heywegner.com"
      name_servers = ["ns-1.awsdns-01.com", "ns-2.awsdns-02.org", "ns-3.awsdns-03.net", "ns-4.awsdns-04.co.uk"]
    }
  }
}

variables {
  platform_account_id = "111122223333"
  parent_domain_name  = "heywegner.com"
  reserved_labels     = ["www", "api", "admin", "mail"]
  tenants = {
    joe = {
      workload_account_id = "444455556666"
    }
    scott = {
      workload_account_id = "777788889999"
    }
  }
}

run "tenant_dns_roles_are_scoped" {
  command = plan

  assert {
    condition     = output.parent_zone_id == "Z0123456789ABCDEFGHIJ"
    error_message = "The parent zone must come from the pre-existing hosted zone data source."
  }

  assert {
    condition     = contains(keys(output.tenant_dns_role_arns), "joe") && contains(keys(output.tenant_dns_role_arns), "scott")
    error_message = "One DNS delegation role must be created per tenant."
  }

  assert {
    condition     = aws_iam_role.tenant_dns["joe"].name == "family-paas-joe-dns"
    error_message = "Tenant DNS roles must use the family-paas-<tenant>-dns naming convention."
  }

  assert {
    condition     = jsondecode(aws_iam_role.tenant_dns["joe"].assume_role_policy).Statement[0].Principal.AWS == "arn:aws:iam::444455556666:root"
    error_message = "The DNS role must trust only the tenant's workload account."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") == "DelegateTenantNamespaceRecords" &&
      contains(try(statement.Condition["ForAllValues:StringLike"]["route53:ChangeResourceRecordSetsNormalizedRecordNames"], []), "*.heywegner.com") &&
      contains(try(statement.Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsRecordTypes"], []), "NS") &&
      contains(try(statement.Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"], []), "CREATE") &&
      contains(try(statement.Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"], []), "UPSERT") &&
      contains(try(statement.Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"], []), "DELETE")
    ])
    error_message = "The role must allow NS delegation changes only for normalized names under *.heywegner.com."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") == "DenyPlatformReservedNames" &&
      try(statement.Effect, "") == "Deny" &&
      contains(try(statement.Condition["ForAnyValue:StringEquals"]["route53:ChangeResourceRecordSetsNormalizedRecordNames"], []), "www.heywegner.com") &&
      contains(try(statement.Condition["ForAnyValue:StringEquals"]["route53:ChangeResourceRecordSetsNormalizedRecordNames"], []), "api.heywegner.com")
    ])
    error_message = "Platform-reserved names must have an explicit Deny statement."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") == "DenyMultiLabelNames" &&
      try(statement.Effect, "") == "Deny" &&
      contains(try(statement.Condition["ForAnyValue:StringLike"]["route53:ChangeResourceRecordSetsNormalizedRecordNames"], []), "*.*.heywegner.com")
    ])
    error_message = "Multi-label names under the parent domain must be denied so delegations are single-label only."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") == "ReadParentZone" &&
      try(contains(statement.Action, "route53:ListResourceRecordSets"), false) &&
      try(contains(statement.Action, "route53:GetHostedZone"), false)
    ])
    error_message = "The role must allow reading the parent zone and hosted zone details for Terraform's record resource."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") == "ReadChangeStatus" &&
      try(contains(statement.Action, "route53:GetChange"), false)
    ])
    error_message = "The role must allow reading change status to wait for INSYNC."
  }
}

run "reserved_labels_can_be_empty" {
  command = plan

  variables {
    reserved_labels = []
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") != "DenyPlatformReservedNames"
    ])
    error_message = "An empty reserved label list must not create an invalid empty Deny condition."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(aws_iam_role_policy.tenant_dns["joe"].policy).Statement :
      try(statement.Sid, "") == "DenyMultiLabelNames" &&
      try(statement.Effect, "") == "Deny"
    ])
    error_message = "The multi-label deny must remain unconditional even when reserved_labels is empty."
  }
}
