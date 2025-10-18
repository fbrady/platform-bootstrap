App Runner “-next” Load Tests

What this adds
- k6 script: `ci/perf/k6/apprunner-load-test.js`
- Wrapper: `ci/perf/run-apprunner-load-tests.sh` — discovers all App Runner services with names ending in `-next` (configurable) in `AWS_REGION`, and runs k6 for each.
- GitHub Actions workflow: `.github/workflows/apprunner-load-test-next.yml` — manual trigger that assumes `secrets.AWS_ROLE_TO_ASSUME` via OIDC.

Local usage
1) Ensure aws, k6, and jq are installed and AWS credentials exported.
2) Run:
   AWS_REGION=eu-west-1 \
   TARGET_PATHS='/,/health,/status' \
   VUS=10 \
   THRESHOLD_P95_MS=500 THRESHOLD_ERROR_RATE=0.01 THRESHOLD_CHECKS=0.99 \
   bash ci/perf/run-apprunner-load-tests.sh

Optional environment variables
- SERVICE_SUFFIX: filter suffix (default `-next`).
- INCLUDE_SERVICES: space-separated exact service names to include.
- EXCLUDE_SERVICES: space-separated exact service names to exclude.
- MAX_SERVICES: limit how many services to test (0 = all).
- STAGE_PROFILE: JSON array of k6 stages, e.g. `[{"duration":"1m","target":20},{"duration":"3m","target":20},{"duration":"30s","target":0}]`.
- TEST_HEADER_NAME/TEST_HEADER_VALUE: custom header to tag traffic or bypass auth.
- AUTH_HEADER: full Authorization header value (e.g., `Bearer <token>`).
- REQUEST_TIMEOUT_MS: per-request timeout (default 60000).
- DISABLE_STATUS_CHECK=1: do not assert status code range (useful when probing unknown paths).
- EXPECTED_STATUS_MIN/MAX: set expected status range when status checks are enabled (defaults 200..399).

Cookie-based auth (optional)
- Set `AUTH_MODE=cookie` and provide:
  - `LOGIN_BASE_URL`: e.g., `https://api-staging-user-clone.lunch.team` (preferred for “-next”).
  - `USER_EMAIL` and `USER_PASS`: provided via env or CI secrets (do not commit).
  - `LOGIN_PATHS` (optional): JSON array or CSV of login endpoints to try; defaults include `/login,/auth/login,/session,/api/login,/users/login`.
- The script obtains a session cookie and passes it to k6 as a `Cookie` header.

CI usage
- Manually run “App Runner Load Test (-next)” workflow. Customize inputs for region, thresholds, and headers as needed.
- The workflow fails if any service breaches thresholds, gating promotion.
- To use cookie auth, set `auth_mode=cookie`, provide `login_base_url`, and add `TEST_USER_EMAIL`/`TEST_USER_PASS` as repo/environment secrets.
