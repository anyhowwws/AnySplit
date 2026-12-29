# Personal and account identifiers. This repository is public, so they live in
# AnyPlatform's secret store (AWS Secrets Manager, platform/<name>), pasted there
# once by the owner, and are read at plan time.
#
# None is a credential, which is why a data source is acceptable here even though
# it writes the values into state: the bot token, webhook secret and user-reference
# key must never be read this way — see the SSM note in main.tf. Everything decoded
# below stays marked sensitive, so a plan prints "(sensitive value)".

data "aws_secretsmanager_secret_version" "owner_contacts" {
  secret_id = "platform/anysplit-owner-contacts"
}

data "aws_secretsmanager_secret_version" "anthropic_federation" {
  secret_id = "platform/anysplit-anthropic-federation"
}

locals {
  owner_contacts       = jsondecode(data.aws_secretsmanager_secret_version.owner_contacts.secret_string)
  anthropic_federation = jsondecode(data.aws_secretsmanager_secret_version.anthropic_federation.secret_string)

  # Telegram user id permitted to use /test. An empty string disables the command.
  test_user_id = local.owner_contacts.test_user_id

  # Where alarms and the daily digest go. AWS sends a confirmation link when a
  # subscription is created; nothing is delivered until it is clicked.
  alarm_email  = local.owner_contacts.alarm_email
  report_email = local.owner_contacts.report_email

  # The parser authenticates to the Anthropic API with no API key: it mints an
  # AWS-signed JWT asserting its own role ARN and exchanges it for a short-lived
  # token. These name the Console resources that exchange targets. Holding all of
  # them grants nothing without being able to assume the parser's role.
  anthropic_federation_rule_id = local.anthropic_federation.rule_id
  anthropic_organization_id    = local.anthropic_federation.organization_id
  anthropic_service_account_id = local.anthropic_federation.service_account_id
}
