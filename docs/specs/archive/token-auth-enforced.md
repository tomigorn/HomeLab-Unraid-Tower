# Nextcloud: app passwords only for WebDAV/OCS (`token_auth_enforced`)

## Goal
A Nextcloud login password (above all the local `admin` one) no longer authenticates WebDAV or OCS; clients use app passwords (Login Flow v2). The browser login (SSO, LAN break-glass) and `occ` stay as they are.

## What it does
`configure.sh` turns `token_auth_enforced` on; check `nextcloud.token-auth-enforced` (`checks/post-update.d/nextcloud.sh`) asserts it and that `admin` stays disabled. Live since 2026-12-21.

## Done-list
| # | Item | Verified by | Result 2026-12-21 |
|---|---|---|---|
| 1 | Existing app tokens per user listed before the switch | `oc_authtoken` query | ✅ 0 tokens: no client could break |
| 2 | `configure.sh` sets it; live `occ config:system:get token_auth_enforced` → `true` | real command, verifier | ✅ |
| 3 | Check `nextcloud.token-auth-enforced`, failing before the switch | check run | ✅ FAIL before, PASS after (14/14) |
| 4 | WebDAV PROPFIND with a login password → 401, LAN via Traefik and `:8080` | real `curl` | ✅ 207 before → 401 after, both |
| 5 | Same with an app password → 207; test user deleted after | real `curl` | ✅ 207 both; `tokentest` deleted |
| 6 | SSO web login still works | redirect chain + real canary login (verifier) | ◐ `/login` → 302 user_oidc → 303 sso ✅; real canary login passed password + TOTP but stopped at the SSO's first-time consent page (screenshot tool can't click Continue), Files not shown |
| 7 | From outside (Cloudflare edge) still 403 | `curl --resolve` | ✅ 403 |
| 8 | Local `admin` disabled | `occ user:info admin` | ✅ enabled: false |
| 9 | Canary back to no groups and disabled; tower inhibit removed | Authentik shell, `ls` | ✅ |

## Untouched
- fastpi Traefik (`nextcloud.yml`, PHP2Shell block), Authentik flows/policies, `user_oidc` settings, other users' tokens.

## Decisions
- 2026-12-21: enforce now; outside test is "still 403". Reopening Nextcloud to the internet is its own item in the fastpi repo (PHP ≥ 8.5.12 check, remove the `local-networks@file` line).
- 2026-12-21: no app passwords created ahead; token list checked first (empty).
- 2026-12-21: password tests (items 4, 5) used a temporary local user `tokentest`, not the canary: an SSO user has no Nextcloud password to refuse. Canary only for the SSO login (item 6).
