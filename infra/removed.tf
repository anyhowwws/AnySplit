# Handed over to AnyPlatform, which owns every app's CI identities. Terraform
# forgets these without deleting them. The OIDC provider above all must survive:
# it is the account's only one, and every app's CI signs in through it.

removed {
  from = aws_iam_openid_connect_provider.github
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_iam_role.github_actions
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_iam_role_policy.github_actions
  lifecycle {
    destroy = false
  }
}
