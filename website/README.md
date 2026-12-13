# Corral website

The public product site is [corral.caozc.com](https://corral.caozc.com/). The account and upgrade screens on iPhone and Mac link directly to [Terms of Use](https://corral.caozc.com/terms/) and [Privacy](https://corral.caozc.com/privacy/). Apple’s standard license remains a reference on the terms page. The bilingual [Privacy Notice](https://corral.caozc.com/privacy/) is the canonical public notice. BillingCenter's old Corral privacy path redirects here so links in distributed app builds keep working.

- `npm ci && npm run build` checks types and builds both public pages.
Keep both languages aligned with actual behavior. Review the account deletion handler and storage queries, the managed voice provider, and the Apple purchase flow before changing disclosures. Distinguish host history, Corral usage, unified sign-in and Apple purchases. Never infer a retention period, processing region or legal entity from a technical default or signing certificate.

- `bash scripts/deploy.sh` builds a committed source revision, stages immutable assets and HTML on the existing static gateway, tests its origin routes, and rolls back if origin verification fails. DNS and the wildcard certificate are managed by the existing infrastructure.
- The site shares its TLS host with the managed voice relay. Keep the exact `/v1/voice/ws` WebSocket route in `scripts/openresty.conf`; the operator-managed `snippets/corral-voice-upstream.conf` supplies only the private `proxy_pass` directive. An anonymous upgrade must reach the relay and return its JSON 401. A static 404, redirect, or gateway error fails deployment and triggers rollback. Never put upstream addresses or credentials in site artifacts.
- After deployment, verify `/`, `/terms/`, `/privacy/`, the latest-release link, and the previous billing URL in an anonymous browser. The website has no sign-in, analytics, or checkout.
