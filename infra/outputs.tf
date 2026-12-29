# The $default stage's invoke_url carries a trailing slash. The Mini App
# concatenates paths onto this, so trim it or every request goes to `//api/...`.
output "api_base_url" {
  description = "API Gateway base URL. Build the Mini App with VITE_API_BASE set to this."
  value       = trimsuffix(aws_apigatewayv2_stage.default.invoke_url, "/")
}

output "webhook_url" {
  description = "Pass this to Telegram's setWebhook."
  value       = "${trimsuffix(aws_apigatewayv2_stage.default.invoke_url, "/")}/webhook"
}

output "miniapp_url" {
  description = "Register this with BotFather via /newapp."
  value       = "https://${aws_cloudfront_distribution.miniapp.domain_name}"
}

output "miniapp_bucket" {
  description = "Target for `aws s3 sync miniapp/dist/`."
  value       = aws_s3_bucket.miniapp.bucket
}

output "cloudfront_distribution_id" {
  description = "Needed to invalidate index.html after a Mini App deploy."
  value       = aws_cloudfront_distribution.miniapp.id
}

output "lambda_functions" {
  description = "Function names CI's deploy job ships code to, keyed by bundle name."
  value = {
    api    = aws_lambda_function.api.function_name
    parser = aws_lambda_function.parser.function_name
    report = aws_lambda_function.report.function_name
  }
}

output "bills_table" {
  value = aws_dynamodb_table.bills.name
}

output "parse_queue_url" {
  value = aws_sqs_queue.parse.id
}

output "dlq_url" {
  description = "Inspect failed parses here."
  value       = aws_sqs_queue.parse_dlq.id
}
