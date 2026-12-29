# infra

Terraform for AnySplit. Region defaults to `ap-southeast-1`.

CI plans this directory on every pull request and applies it on `main`. The state
bucket and the roles CI signs in with belong to AnyPlatform, not to this stack —
see [Deploying](../README.md#deploying).

## State

Remote state is in S3, in a versioned bucket AnyPlatform owns. The bucket name
embeds the AWS account id and this repository is public, so it is supplied at
`init` rather than committed: CI passes the `TF_STATE_BUCKET` secret, and a local
plan uses the gitignored `backend.hcl` (copy `backend.hcl.example`).

Locking uses S3 conditional writes (`use_lockfile = true`), so there is no DynamoDB
lock table.

## Inputs

There is no `terraform.tfvars`. Identifiers that should not be in a public repo —
the alarm and report addresses, the `/test` user id, the Anthropic federation ids —
are read from AnyPlatform's secret store in `inputs.tf`. They are not credentials,
so having them in state is acceptable. Actual secrets are handled differently:

## Secrets

Secrets are **never** passed through Terraform. Create them once with the CLI;
Terraform only reads their *paths* and hands those to Lambda, which resolves the
values from SSM at runtime.

```bash
aws ssm put-parameter --name /anysplit/bot-token      --type SecureString --value "123456:ABC..."
aws ssm put-parameter --name /anysplit/webhook-secret --type SecureString --value "$(openssl rand -hex 16)"
# Keyed independently of the bot token, so the token can be rotated without
# re-hashing every pseudonymous user reference. Never rotate this one.
aws ssm put-parameter --name /anysplit/userref-salt   --type SecureString --value "$(openssl rand -hex 32)"
```

Why the indirection: passing a secret's value into a Lambda `environment` block
writes the plaintext into `terraform.tfstate`. That is the same leak as putting
it in a `resource`, one step removed.

There is deliberately no Anthropic API key here. The parser authenticates by
workload identity federation: it calls `sts:GetWebIdentityToken` to mint an
AWS-signed JWT asserting its own role ARN, and the SDK exchanges that for a
short-lived Anthropic token. Nothing static exists to store, rotate, or leak.
The federation rule pins the JWT's `sub` to the parser's exact role ARN, so
holding the role is the credential — see `backend/src/lib/anthropic.ts`.

The paths are declared as **plain strings** in `main.tf`, not as
`data "aws_ssm_parameter"` blocks, and that distinction matters more than it
looks. A data source reads the parameter — decrypted — and stores the value in
state even when only its `.name` or `.arn` is referenced. This project used data
sources for exactly that, referencing only the name, and had all three secrets
sitting in state as a result. Constructing the paths and ARNs by hand costs
nothing: neither is secret, and both appear in this file.

## Credentials

This machine authenticates the AWS CLI with `login_session` (see `~/.aws/config`).
The Terraform AWS provider uses the Go SDK, which **cannot resolve
`login_session`** — running Terraform against the `default` profile fails with
`No valid credential sources found`, even though `aws sts get-caller-identity`
works fine.

The fix is a `terraform` profile in `~/.aws/config` that shells out to the CLI:

```ini
[profile terraform]
region = ap-southeast-1
credential_process = aws configure export-credentials --profile default --format process
```

So every Terraform command here needs `AWS_PROFILE=terraform`.

`--profile default` in that line is load-bearing — pointing it at itself would
recurse. And `credential_process` is preferred over
`eval "$(aws configure export-credentials --format env)"` because the login
session is short-lived (~15 min): static env vars freeze at export time and can
expire midway through a CloudFront apply, whereas Terraform can re-invoke a
credential process to refresh.

CI is unaffected: GitHub Actions authenticates via OIDC role assumption.

## Planning locally

Applying is CI's job; a local plan is only for looking.

```bash
AWS_PROFILE=terraform terraform init -backend-config=backend.hcl
AWS_PROFILE=terraform terraform plan -lock=false
```

## Lambda code

Terraform owns each function's configuration but not its code. CI's `deploy` job
builds the bundles and ships them after every apply, and `lambda.tf` ignores code
changes, so a plan needs no build and never shows a code diff. The stub archive in
`lambda.tf` is only what a brand-new function starts with.

## The CI roles

AnyPlatform creates `gha-anysplit-plan` (read-only, pull requests only) and
`gha-anysplit-apply` (`main` only). Their trust policies match GitHub's immutable
subject — `repo:owner@<owner-id>/name@<repo-id>:…` — because names can be released
and re-registered. If a role suddenly cannot be assumed, CloudTrail records the
subject that was actually presented:

```bash
aws cloudtrail lookup-events \
  --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRoleWithWebIdentity \
  --max-results 5 --query 'Events[].CloudTrailEvent' --output text
```

Every bill in flight lives in the DynamoDB table, so it carries `prevent_destroy`:
a change that forces its replacement fails in the plan.

## Resource inventory

| File | Contains |
|---|---|
| `main.tf` | provider, locals, SSM parameter paths |
| `backend.tf` | S3 remote state, bucket supplied via `backend.hcl` |
| `inputs.tf` | identifiers read from the platform secret store |
| `dynamodb.tf` | bills table, TTL enabled |
| `sqs.tf` | parse queue, DLQ, event source mapping |
| `iam.tf` | one least-privilege role per Lambda |
| `lambda.tf` | both functions, log groups with explicit retention |
| `apigw.tf` | HTTP API, `ANY /{proxy+}`, `$default` stage, CORS |
| `s3.tf` | private Mini App bucket, OAC-only policy |
| `cloudfront.tf` | distribution with SPA error mapping |
| `monitoring.tf` | SNS topic, metric filters, seven alarms |
| `report.tf` | daily usage digest: its own Lambda, role, EventBridge cron, SNS topic |
| `outputs.tf` | URLs and names the deploy steps need |

## Notes

- No custom domain. CloudFront's `*.cloudfront.net` and API Gateway's
  `*.execute-api.*.amazonaws.com` both carry valid HTTPS certificates, which is
  all Telegram requires — so ACM, Route 53, and a `us-east-1` provider alias are
  all absent by design.
- Log retention is set explicitly. Lambda's implicitly-created log groups never
  expire, and you pay for that indefinitely.
- A plan on an unchanged `main` should show no changes. If it doesn't, something was
  changed outside the pipeline.
