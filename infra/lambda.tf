# Log groups are declared explicitly rather than left to Lambda's implicit
# creation: the implicit ones default to never-expire, and you pay for that
# forever. Declaring them also lets the IAM policies scope to a real ARN.
resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.name}-api"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "parser" {
  name              = "/aws/lambda/${local.name}-parser"
  retention_in_days = var.log_retention_days
}

# Terraform owns each function's configuration, not its code: CI's deploy job
# builds the bundles and ships them after every apply. This stub is only what a
# brand-new function starts with, so a plan needs no build.
data "archive_file" "placeholder" {
  type        = "zip"
  output_path = "${path.module}/.build/placeholder.zip"

  source {
    filename = "index.mjs"
    content  = "export const handler = async () => { throw new Error('not deployed yet'); };"
  }
}

locals {
  # Secrets are passed as SSM *paths*, never values — see backend/src/lib/secrets.ts.
  common_env = {
    BILLS_TABLE   = aws_dynamodb_table.bills.name
    MINIAPP_URL   = "https://${aws_cloudfront_distribution.miniapp.domain_name}"
    SSM_BOT_TOKEN = local.ssm.bot_token
    TTL_SECONDS   = tostring(var.ttl_days * 86400)
    # Both functions hash user ids before logging them, so both need the key.
    SSM_USERREF_SALT = local.ssm.userref_salt
  }
}

# Handles the Telegram webhook AND the Mini App REST routes. Must ack Telegram
# in under ~3s, so the webhook path only writes a row and enqueues.
resource "aws_lambda_function" "api" {
  function_name = "${local.name}-api"
  role          = aws_iam_role.api.arn
  handler       = "index.handler"
  runtime       = "nodejs22.x"
  architectures = ["arm64"] # cheaper per ms, and nothing here is native

  filename = data.archive_file.placeholder.output_path

  timeout     = 15
  memory_size = 512

  environment {
    variables = merge(local.common_env, {
      PARSE_QUEUE_URL    = aws_sqs_queue.parse.id
      SSM_WEBHOOK_SECRET = local.ssm.webhook_secret
      TEST_USER_ID       = local.test_user_id

      # Ceilings on paid vision calls. Env vars rather than constants so a limit
      # can be raised mid-incident with an apply instead of a code deploy.
      RATE_USER_HOUR  = var.rate_user_hour
      RATE_USER_DAY   = var.rate_user_day
      RATE_GLOBAL_DAY = var.rate_global_day
    })
  }

  depends_on = [aws_cloudwatch_log_group.api]

  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }
}

# SQS-triggered. Does the vision call and the DB write, then edits the original
# Telegram message. 60s is generous for one image; the queue's visibility
# timeout (180s) stays comfortably above it.
resource "aws_lambda_function" "parser" {
  function_name = "${local.name}-parser"
  role          = aws_iam_role.parser.arn
  handler       = "index.handler"
  runtime       = "nodejs22.x"
  architectures = ["arm64"]

  filename = data.archive_file.placeholder.output_path

  timeout = 60
  # Receipt images are held in memory as base64 before the API call, and more
  # memory also buys proportionally more CPU for the JSON work.
  memory_size = 1024

  # Concurrency is capped on the SQS event source mapping rather than reserved
  # here — see the scaling_config in sqs.tf for why.

  environment {
    variables = merge(local.common_env, {
      VISION_MODEL = var.vision_model

      # Workload identity federation. Not secrets: none of these grants
      # anything without an AWS-signed JWT whose `sub` matches the rule.
      ANTHROPIC_FEDERATION_RULE_ID = local.anthropic_federation_rule_id
      ANTHROPIC_ORGANIZATION_ID    = local.anthropic_organization_id
      ANTHROPIC_SERVICE_ACCOUNT_ID = local.anthropic_service_account_id
      ANTHROPIC_WORKSPACE_ID       = var.anthropic_workspace_id
    })
  }

  depends_on = [aws_cloudwatch_log_group.parser]

  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }
}
