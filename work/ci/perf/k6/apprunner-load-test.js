import http from 'k6/http'
import { check, sleep } from 'k6'

// Environment-driven configuration
const RAW_URL = __ENV.TARGET_URL || ''
if (!RAW_URL) {
  throw new Error('TARGET_URL is required')
}

// Ensure scheme (default to https for App Runner)
let BASE_URL = RAW_URL.trim()
if (!/^https?:\/\//i.test(BASE_URL)) {
  BASE_URL = `https://${BASE_URL}`
}

// Paths: JSON array or comma-separated list; default to '/'
let paths = ['/']
if (__ENV.TARGET_PATHS) {
  try {
    const parsed = JSON.parse(__ENV.TARGET_PATHS)
    if (Array.isArray(parsed) && parsed.length > 0) paths = parsed
  } catch (_) {
    const parts = (__ENV.TARGET_PATHS || '').split(',').map(s => s.trim()).filter(Boolean)
    if (parts.length > 0) paths = parts
  }
}

// Stages: JSON array of { duration, target }
let stages
if (__ENV.STAGE_PROFILE) {
  try {
    const p = JSON.parse(__ENV.STAGE_PROFILE)
    if (Array.isArray(p) && p.length) stages = p
  } catch (_) {}
}
// Default profile: quick warm-up, hold, ramp-down
if (!stages) {
  stages = [
    { duration: '30s', target: Number(__ENV.VUS || 10) },
    { duration: '2m', target: Number(__ENV.VUS || 10) },
    { duration: '30s', target: 0 },
  ]
}

const P95 = Number(__ENV.THRESHOLD_P95_MS || 500)
const ERR = Number(__ENV.THRESHOLD_ERROR_RATE || 0.01)
const CHK = Number(__ENV.THRESHOLD_CHECKS || 0.99)
const DISABLE_STATUS_CHECK = (__ENV.DISABLE_STATUS_CHECK === '1')
const EXPECTED_MIN = Number(__ENV.EXPECTED_STATUS_MIN || 200)
const EXPECTED_MAX = Number(__ENV.EXPECTED_STATUS_MAX || 399)

const REQ_TIMEOUT = Number(__ENV.REQUEST_TIMEOUT_MS || 60000)
const TEST_HEADER_NAME = __ENV.TEST_HEADER_NAME || ''
const TEST_HEADER_VALUE = __ENV.TEST_HEADER_VALUE || ''
const AUTH_HEADER = __ENV.AUTH_HEADER || '' // e.g., "Bearer <token>"
const COOKIE = __ENV.COOKIE || '' // e.g., "JSESSIONID=..." or full cookie string

const baseUrl = BASE_URL.replace(/\/$/, '')
const baseHost = baseUrl.replace(/^https?:\/\//, '')

export const options = {
  discardResponseBodies: false,
  stages,
  insecureSkipTLSVerify: false,
  thresholds: {
    http_req_failed: [`rate<${ERR}`],
    http_req_duration: [`p(95)<${P95}`],
    checks: [`rate>${CHK}`],
  },
}

function buildHeaders() {
  const headers = { 'User-Agent': 'k6-apprunner-next-test', 'X-LoadTest': 'true' }
  if (TEST_HEADER_NAME && TEST_HEADER_VALUE) headers[TEST_HEADER_NAME] = TEST_HEADER_VALUE
  if (AUTH_HEADER) headers['Authorization'] = AUTH_HEADER
  if (COOKIE) headers['Cookie'] = COOKIE
  return headers
}

export default function () {
  const path = paths[Math.floor(Math.random() * paths.length)]
  const url = `${baseUrl}${path.startsWith('/') ? '' : '/'}${path}`

  const res = http.get(url, {
    headers: buildHeaders(),
    timeout: REQ_TIMEOUT,
    tags: {
      service: baseHost,
      path,
      target: 'apprunner-next',
    },
  })

  // Accept 2xx/3xx as pass. Adjust if 401 expected, etc.
  let ok = true
  if (!DISABLE_STATUS_CHECK) {
    ok = check(res, {
      'status expected': (r) => r.status >= EXPECTED_MIN && r.status <= EXPECTED_MAX,
    })
  }

  if (!ok && __ENV.DEBUG === '1') {
    // Log a short error line without dumping full body
    console.error(`Request failed ${res.status} ${res.request.method} ${path}`)
  }

  // small think time; adjust for desired RPS
  sleep(0.2 + Math.random() * 0.3)
}
