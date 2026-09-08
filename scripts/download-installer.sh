#!/usr/bin/env bash

sign_download_url() {
  local url="$1" response signed_url
  # Match the public QQ website's download flow. QQNTV2 URLs from
  # windowsConfig.js return HTTP 403 until GetSign adds sign/t parameters.
  if ! response=$(curl -fsSL --connect-timeout 10 --max-time 30 --retry 3 \
      -H 'Content-Type: application/json' \
      -H 'x-oidb: {"uint32_command":"0x9b8e","uint32_service_type":1}' \
      --data "$(jq -nc --arg url "$url" '{url:$url}')" \
      'https://im.qq.com/http2rpc/gotrpc/noauth/trpc.qqntv2.urlsign.UrlSign/GetSign'); then
    echo '::error::Failed to request QQ download signature' >&2
    return 1
  fi
  if ! signed_url=$(jq -er '
      select(.retcode == 0) | .data.url |
      select(type == "string") | select(startswith("https://"))
    ' <<< "$response" 2>/dev/null); then
    echo '::error::QQ signing API did not return a valid HTTPS download URL' >&2
    return 1
  fi
  printf '%s\n' "$signed_url"
}

download_installer() {
  local url="$1" out="$2" ip="$3"
  local args=()
  # Keep legacy QQNT links independent of the signing service. Sign each V2
  # installer immediately before download; never persist the temporary URL.
  if [[ "$url" == https://qqdl.gtimg.cn/qqfile/QQNTV2/* ]]; then
    url=$(sign_download_url "$url") || return 1
  fi
  if [[ -n "$ip" ]]; then args=(--resolve "qqdl.gtimg.cn:443:$ip"); fi
  if curl -fsSL --retry 3 --retry-all-errors --retry-delay 5 --connect-timeout 20 --max-time 900 \
       "${args[@]}" --dump-header "${out}.headers" -o "$out" "$url"; then
    return 0
  fi
  if [[ -n "$ip" ]]; then
    echo "::warning::Download via resolved IP failed, retrying direct"
    curl -fsSL --retry 3 --retry-all-errors --retry-delay 5 --connect-timeout 20 --max-time 900 \
      --dump-header "${out}.headers" -o "$out" "$url"
  else
    return 1
  fi
}
