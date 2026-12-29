# AnySplit

A Telegram bot that splits a restaurant bill from a photo of the receipt.

One person photographs the receipt and assigns each item to a name in a Telegram
Mini App. AnySplit produces a per-person total, in the receipt's own currency,
with service charge and tax folded in proportionally, and sends it back either
as one forwardable message per person or as a single consolidated message to
paste into a group chat. Each message carries the full breakdown inline — no
links to follow.

A night with several bills becomes one split: **➕ Add another receipt** under
a parsed receipt attaches the next photo to the same bill, up to eight, each
grossed up by its own service charge and tax. When different people paid
different receipts, the balances are netted into the fewest payments.

Built for Singapore, where a receipt might stack 10% service charge and then 9%
GST, or have neither — so both are read off the receipt rather than configured.
Receipts in other currencies are read too — JPY, MYR, USD, and a dozen others —
defaulting to SGD only when the receipt gives no indication otherwise.

**Live.** Deployed and working end to end: photo in, per-person or group
messages out.

This README is the operational half: how to run, deploy, and debug it.
**[DESIGN.md](DESIGN.md)** is the other half — architecture, application flow,
the invariants the arithmetic rests on, privacy and security posture, and the
reasoning behind each decision. [infra/README.md](infra/README.md) covers the
Terraform specifics: bootstrap, credentials, and the CI role.

## Layout

```
AnySplit/
├── shared/          types, money, currency, calc, receipts, settle, payee — imported by BOTH backend and miniapp
├── backend/         three Lambdas: `api` (webhook + REST), `parser` (vision), `report` (daily digest)
├── miniapp/         React + Vite + Tailwind, static, served from CloudFront
├── infra/           Terraform
└── scripts/parse.ts offline harness for measuring parse accuracy
```

## Prerequisites

- **Node 22+** (CI builds on 22).
- Terraform **1.15.8**, the version CI pins, and AWS credentials — only to run a
  plan locally. Note the `AWS_PROFILE=terraform` requirement — see
  [infra/README.md](infra/README.md#credentials) for why the default profile does
  not work.
- A bot token from [@BotFather](https://t.me/BotFather).
- An Anthropic API key **only for `scripts/parse.ts`**. The deployed bot has
  none: the parser authenticates by workload identity federation, exchanging an
  AWS-signed assertion of its own IAM role for a short-lived token. See
  [DESIGN.md § Security posture](DESIGN.md#security-posture).

## Deploying

**`main` deploys itself, and nothing else does.** Changes ship by pull request.
[`.github/workflows/ci.yml`](.github/workflows/ci.yml) typechecks and builds both
packages, runs the security scanners, and posts the `terraform plan` as a comment.
Once the PR is merged, the same workflow applies Terraform, ships the three Lambda
bundles, rebuilds the Mini App against the live API URL, syncs it to S3, and
invalidates `index.html`. Nobody applies from a laptop.

A plan that would delete or replace anything fails the PR until the owner adds the
`allow-destroy` label.

There are no AWS keys in GitHub. CI signs in through GitHub's OIDC provider with
two roles: a read-only one that only pull requests can assume, and one that applies
and deploys, which only `main` can assume.

### AnyPlatform

AnySplit runs on AnyPlatform, the owner's shared setup for all of their apps. It
provides:

| Provided by AnyPlatform | Used here for |
|---|---|
| The `gha-anysplit-plan` and `gha-anysplit-apply` roles, and the GitHub OIDC provider | CI's access to AWS |
| The Terraform state bucket | `infra/backend.tf` |
| Two entries in AWS Secrets Manager, `platform/anysplit-…` | The identifiers read in [`infra/inputs.tf`](infra/inputs.tf) |
| A monthly budget with alerts | Cost |
| The `_guard`, `_security` and `_terraform` workflows, copied in unmodified | The pipeline above |

CI needs three repository secrets, all written by AnyPlatform's tooling:
`AWS_PLAN_ROLE_ARN`, `AWS_APPLY_ROLE_ARN` and `TF_STATE_BUCKET`. They are secrets
rather than variables because each embeds the AWS account id, and this
repository's logs are public.

**Not on AnyPlatform?** These are the pieces the platform stands in for, and what
takes each one's place:

- **State:** a private, versioned S3 bucket, its name in the `TF_STATE_BUCKET`
  secret.
- **CI access:** a GitHub OIDC provider in the AWS account, and two IAM roles that
  trust the repository's numeric ids: one read-only for `pull_request`, one that
  can apply for `refs/heads/main`.
- **Inputs:** the two Secrets Manager entries `infra/inputs.tf` reads, each a JSON
  object: `platform/anysplit-owner-contacts` with `alarm_email`, `report_email` and
  `test_user_id`, and `platform/anysplit-anthropic-federation` with `rule_id`,
  `organization_id` and `service_account_id`.
- **Budget:** optional; an AWS budget of your own.

This describes how the project is put together. It is not permission to run or
copy it: see [Licence](#licence).

### Set up once, outside the pipeline

- The bot token, webhook secret and user-reference key live in SSM — see
  [infra/README.md](infra/README.md#secrets).
- Telegram has to be told where the webhook is:

  ```bash
  curl -X POST "https://api.telegram.org/bot$BOT_TOKEN/setWebhook" \
    -d "url=$(AWS_PROFILE=terraform terraform -chdir=infra output -raw webhook_url)" \
    -d "secret_token=$WEBHOOK_SECRET"
  ```

  Verify with `getWebhookInfo`; check `pending_update_count` and
  `last_error_message`.
- BotFather → `/newapp` → attach the `miniapp_url` output.

## Working from another machine

Shipping from another machine needs nothing beyond push access. For local work,
these are untracked because they hold secrets or identifiers that should not be in
a public repo:

| What | Where it comes from |
|---|---|
| `.env` | `cp .env.example .env`, then paste your Anthropic key. Only needed for `scripts/parse.ts` |
| `infra/backend.hcl` | `cp backend.hcl.example backend.hcl` — the Terraform state bucket, whose name embeds the AWS account id. Only needed for a local plan |
| AWS credentials | `aws login`, plus the `terraform` profile described in [infra/README.md](infra/README.md#credentials) |
| `node_modules/` | `npm ci` in both `backend/` and `miniapp/` |

There is no `terraform.tfvars` any more: those values are in the platform's secret
store. The bot token, webhook secret, and user-reference HMAC key are in SSM and
are never on disk at all.

To prove a change to receipt parsing before it ships — it is the highest-risk part
of the whole system:

```bash
cd backend && npm ci
node --env-file=../.env --experimental-strip-types ../scripts/parse.ts ../receipts/*.jpeg
# Looking for: the subtotal reconciles on ~9 of 10 real receipts.
```

## Debugging

Logs are single-line JSON. Every line carries the ambient context — `updateId`,
`billId`, `sqsMessageId` — attached automatically via `AsyncLocalStorage`, so one
filter reconstructs a whole bill across both Lambdas.

```bash
aws logs tail /aws/lambda/anysplit-api --follow --since 15m
```

Trace one bill end to end, across both functions:

```bash
aws logs tail /aws/lambda/anysplit-api /aws/lambda/anysplit-parser --since 1h --filter-pattern '"aK9x2mQp7Lz4"'
```

The lines worth knowing:

| Message | Means |
|---|---|
| `update received` | webhook arrived; `kind`, `chatType`, `coldStart` |
| `duplicate update dropped` | Telegram redelivered. **Without a matching `update handled`, the first attempt is failing and the retry is being suppressed on top of it** — that combination is what a dead bot looks like |
| `update handled but over telegram ack budget` | slower than ~2.5s; Telegram is about to redeliver |
| `telegram api ok` / `rejected` / `transport failed` | one line per Telegram call. `rejected` = Telegram said no; `transport failed` = the request never left the process |
| `rate limited` | a quota tier refused a receipt before any spend; `scope` says which |
| `image preprocessed` | `cropped` and `keptFraction`. `cropped:false` means the crop bailed and accuracy will be lower |
| `vision call complete` | `inputTokens` scales with image area — a jump usually means cropping stopped working, not longer receipts |
| `receipt parsed` | `reconciled:false` means items don't match the printed subtotal |
| `vision output outside supported currency list, defaulting` | The model named a currency `shared/currency.ts` doesn't know how to format; the bill fell back to SGD with a note asking the payer to check. Rare — worth a look if it's not |

**Two deliberate omissions.** No message text, item names, or image bytes are ever
logged — a log line is storage, and AnySplit promises receipts aren't stored. For
commands only the verb is recorded, so `/start <billId>` logs as `/start`.
Separately, bot tokens are scrubbed from every line: HTTP clients quote the URL
they failed on, Telegram URLs embed the token, and a token in CloudWatch would
outlive any rotation.

Eight CloudWatch alarms and a daily usage digest cover what the logs alone would
not; [DESIGN.md § Observability](DESIGN.md#observability) explains what each one
is there to catch.

### How many people have used it

```bash
cd backend && AWS_PROFILE=terraform npm run users
```

Counted from the `usr#` rows in DynamoDB — one per person, no expiry, written
since the day the bot went up. Not from the `NewUsers` metric: a metric filter
starts at zero when it is created and cannot see a signup logged before that, so
it undercounts by however many people arrived first.

The daily digest reads a counter kept beside those rows rather than counting
them, because the report Lambda is deliberately not allowed to scan the table.
If the two ever disagree the script says so, and `npm run users -- --reconcile`
sets the counter back to the counted value.

### `/test` — exercising the flow without paying for a vision call

`/test` runs ten canned receipts through the real `deriveBill()` logic — the
whole flow, including the validation failure paths and three multi-currency cases
(`tokyo`, a zero-decimal JPY receipt; `kl`, a two-decimal MYR one; `unsure`, a
CHF receipt outside the supported list, which trips the currency check), with
only the model call skipped. It is gated to the single Telegram id in `TEST_USER_ID`, and
an empty setting disables it, so an unconfigured deployment fails closed. Send
`/test` with no argument for the menu.

## Cost

$1–3/month of AWS, mostly inside the free tier, plus vision calls — roughly
$26–31 per thousand receipts at Sonnet 5 standard pricing.

## Licence

**All rights reserved.** This repository is public so the design and the code can
be read — see [DESIGN.md](DESIGN.md) — not so they can be reused. No licence to
use, run, copy, modify or distribute is granted; see [LICENSE](LICENSE). Ask by
opening an issue if you want to.
