# AnySplit

A Telegram bot and Mini App that split a restaurant bill from a photo of the receipt. AWS Lambda, DynamoDB and CloudFront, in Terraform. `README.md` covers running it, `DESIGN.md` the reasoning.

## Shipping

- Branch → commit → push → `gh pr create` → `gh pr checks --watch` → `gh pr merge --squash --delete-branch`. CI applies `infra/` and deploys on `main`; never apply locally or push to `main`.
- A ⛔ in the Terraform plan comment means the plan deletes or replaces something: stop and ask the owner.
- CI identities, the state bucket, the budget and platform secrets live in AnyPlatform (`apps.json`). New secret: `/add-secret <name> anysplit`.
- This repo and its Actions logs are public: never print an account id, an email or a Lambda's environment.
