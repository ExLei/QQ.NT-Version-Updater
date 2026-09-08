#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$REPO_ROOT/scripts/download-installer.sh"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

SOURCE_URL='https://qqdl.gtimg.cn/qqfile/QQNTV2/9.9.35/release/8a8b2a64/QQ_9.9.35_260902_x64_01.exe'
SIGNED_URL="${SOURCE_URL}?sign=test-signature&t=test-expiry"
SIGN_ENDPOINT='https://im.qq.com/http2rpc/gotrpc/noauth/trpc.qqntv2.urlsign.UrlSign/GetSign'

fail() { echo "FAIL: $*" >&2; exit 1; }

# Only the HTTP boundary is mocked. Exercise the production Bash downloader,
# JSON parsing and CDN fallback without relying on expiring upstream links.
curl() {
  local url="${*: -1}" out='' headers='' body='' oidb='' content_type=''
  local resolved=false arg
  while (($#)); do
    arg="$1"; shift
    case "$arg" in
      -o|--output) out="$1"; shift ;;
      -D|--dump-header) headers="$1"; shift ;;
      --data|--data-raw|--data-binary) body="$1"; shift ;;
      -H|--header)
        case "$1" in
          'x-oidb: '*) oidb="${1#x-oidb: }" ;;
          'Content-Type: '*) content_type="${1#Content-Type: }" ;;
        esac
        shift ;;
      --resolve) resolved=true; shift ;;
    esac
  done
  if [[ "$url" == "$SIGN_ENDPOINT" ]]; then
    echo sign >> "$TEST_DIR/calls"
    [[ "$content_type" == application/json ]] || return 90
    [[ "$(jq -r '.url' <<< "$body")" == "$SOURCE_URL" ]] || return 91
    jq -e '.uint32_command == "0x9b8e" and .uint32_service_type == 1' <<< "$oidb" >/dev/null || return 92
    [[ "$SCENARIO" != signing_unavailable ]] || return 28
    case "$SCENARIO" in
      rejected) echo '{"retcode":1,"data":{"url":"https://qqdl.gtimg.cn/invalid.exe"}}' ;;
      malformed) echo '<html>upstream error</html>' ;;
      missing_url) echo '{"retcode":0,"data":{}}' ;;
      empty_url) echo '{"retcode":0,"data":{"url":""}}' ;;
      invalid_type) echo '{"retcode":0,"data":{"url":123}}' ;;
      invalid_scheme) echo '{"retcode":0,"data":{"url":"http://qqdl.gtimg.cn/invalid.exe"}}' ;;
      *) jq -nc --arg url "$SIGNED_URL" '{retcode:0,data:{url:$url}}' ;;
    esac
    return 0
  fi
  echo "download resolved=$resolved" >> "$TEST_DIR/calls"
  if [[ "$url" == *'/QQNTV2/'* && "$url" != "$SIGNED_URL" ]]; then
    echo 'curl: (22) The requested URL returned error: 403' >&2
    return 22
  fi
  if [[ "$SCENARIO" == download_failed || ( "$SCENARIO" == fallback && "$resolved" == true ) ]]; then
    return 22
  fi
  printf 'MZinstaller fixture' > "$out"
  if [[ -n "$headers" ]]; then
    printf 'HTTP/2 200\r\nLast-Modified: Wed, 02 Sep 2026 08:00:00 GMT\r\n\r\n' > "$headers"
  fi
}

reset_case() {
  SCENARIO="$1"
  : > "$TEST_DIR/calls"
  rm -f "$TEST_DIR/installer.exe" "$TEST_DIR/installer.exe.headers"
}

reset_case signed
download_installer "$SOURCE_URL" "$TEST_DIR/installer.exe" '' || fail 'QQNTV2 requires signing before download (HTTP 403 without it)'
[[ "$(cat "$TEST_DIR/installer.exe")" == 'MZinstaller fixture' ]] || fail 'installer was not downloaded'
[[ "$(head -1 "$TEST_DIR/calls")" == sign ]] || fail 'download must be signed first'
[[ -s "$TEST_DIR/installer.exe.headers" ]] || fail 'preserve download response headers for metadata'
echo 'PASS: signed QQNTV2 download and response headers'

reset_case fallback
download_installer "$SOURCE_URL" "$TEST_DIR/installer.exe" '192.0.2.1' || fail 'direct fallback'
[[ "$(grep -c '^sign$' "$TEST_DIR/calls")" == 1 ]] || fail 'reuse signature for direct fallback'
[[ "$(grep -c '^download' "$TEST_DIR/calls")" == 2 ]] || fail 'try resolved IP then direct'
echo 'PASS: signed download survives CDN IP fallback'

reset_case legacy
download_installer "${SOURCE_URL/QQNTV2/QQNT}" "$TEST_DIR/installer.exe" '' || fail 'legacy download'
[[ "$(grep -c '^sign$' "$TEST_DIR/calls")" == 0 ]] || fail 'legacy URLs need no signing API'
echo 'PASS: legacy unsigned URLs remain supported'

for scenario in signing_unavailable rejected malformed missing_url empty_url invalid_type invalid_scheme; do
  reset_case "$scenario"
  if download_installer "$SOURCE_URL" "$TEST_DIR/installer.exe" '' 2> "$TEST_DIR/expected-error.log"; then
    fail "accepted bad signing response: $scenario"
  fi
  [[ "$(grep -c '^download' "$TEST_DIR/calls")" == 0 ]] || fail "downloaded without a valid signature: $scenario"
  [[ ! -e "$TEST_DIR/installer.exe" ]] || fail "created installer after signing failure: $scenario"
  echo "PASS: $scenario fails before download"
done

reset_case download_failed
if download_installer "$SOURCE_URL" "$TEST_DIR/installer.exe" '192.0.2.1'; then
  fail 'download failure must propagate to the workflow'
fi
echo 'PASS: download failure is not hidden'
