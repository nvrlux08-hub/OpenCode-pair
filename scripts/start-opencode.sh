#!/usr/bin/env bash
# Start an OpenCode 2 server on this machine (GitHub Actions runner or
# Codespace), expose it through a temporary Cloudflare tunnel, and print a
# pairing link for the iOS app.
#
# Required env:
#   OPENCODE_API_KEY   OpenCode Console key (Zen/Go). In Actions/Codespaces
#                      provide it as a secret, never commit it.
# Optional env:
#   TS_AUTHKEY         Tailscale auth key (reusable + ephemeral). If set, the
#                      runner joins your tailnet as "opencode-session" and the
#                      server is reachable privately at its 100.x address —
#                      no public tunnel. Phone needs the Tailscale app on.
#   OPENCODE_PASSWORD  Server password. Generated if unset (printed once in
#                      the pairing summary; treat it like a key).
#   OPENCODE_PORT      Default 4096.
#   SESSION_MINUTES    How long to keep the session alive. Default 120.
set -euo pipefail

PORT="${OPENCODE_PORT:-4096}"
SESSION_MINUTES="${SESSION_MINUTES:-120}"
export PATH="$HOME/.opencode/bin:$PATH"

if [ -z "${OPENCODE_API_KEY:-}" ]; then
  echo "ERROR: OPENCODE_API_KEY is not set. Add it as a repository/Codespaces secret." >&2
  exit 1
fi

# --- install OpenCode 2 if missing -------------------------------------------
if ! command -v opencode >/dev/null 2>&1; then
  echo "Installing OpenCode..."
  curl -fsSL https://opencode.ai/v2/install | bash
  export PATH="$HOME/.opencode/bin:$PATH"
fi
opencode --version || true

# --- server password ----------------------------------------------------------
if [ -z "${OPENCODE_PASSWORD:-}" ]; then
  OPENCODE_PASSWORD="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)"
  GENERATED_PASSWORD=1
else
  GENERATED_PASSWORD=0
fi
export OPENCODE_PASSWORD
# Keep the password and key out of CI logs.
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  # NOTE: do NOT mask the generated session password — masking also redacts
  # it from the run summary, and the user needs to read it there to connect.
  # This is a private repo; the summary/log are private. Real secrets stay masked.
  echo "::add-mask::$OPENCODE_API_KEY"
  [ -n "${TS_AUTHKEY:-}" ] && echo "::add-mask::$TS_AUTHKEY"
fi
USE_TS=0
[ -n "${TS_AUTHKEY:-}" ] && USE_TS=1
BIND_HOST="127.0.0.1"
[ "$USE_TS" = "1" ] && BIND_HOST="0.0.0.0"

# --- start the server (shared service for pairing, serve as fallback) --------
PAIRING_OK=0
if opencode service --help >/dev/null 2>&1; then
  opencode service set hostname "$BIND_HOST" || true
  opencode service set port "$PORT" || true
  opencode service set password "$OPENCODE_PASSWORD" || true
  opencode service start || true
  PAIRING_OK=1
fi

# Wait for the API to answer (401 without auth still means "up").
for _ in $(seq 1 30); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/api/info" || true)"
  if [ "$code" = "200" ] || [ "$code" = "401" ]; then break; fi
  sleep 2
done

if [ "$code" != "200" ] && [ "$code" != "401" ]; then
  echo "Shared service did not come up; falling back to 'opencode serve' (manual URL+password connect, no pairing)."
  PAIRING_OK=0
  nohup opencode serve --hostname "$BIND_HOST" --port "$PORT" >opencode-serve.log 2>&1 &
  for _ in $(seq 1 30); do
    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/api/info" || true)"
    if [ "$code" = "200" ] || [ "$code" = "401" ]; then break; fi
    sleep 2
  done
fi
echo "OpenCode API on 127.0.0.1:$PORT (HTTP $code)"

# --- reachability: Tailscale (private) or Cloudflare tunnel (public URL) -----
TUNNEL_URL=""
TUNNEL_PID=""
if [ "$USE_TS" = "1" ]; then
  echo "Joining tailnet as opencode-session..."
  if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | sh
  fi
  sudo tailscaled --state=/tmp/tailscaled.state >/tmp/tailscaled.log 2>&1 &
  sleep 3
  if sudo tailscale up --authkey="$TS_AUTHKEY" --hostname=opencode-session --accept-dns=false; then
    TS_IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
    # Tailscale Serve gives a real https://<name>.<tailnet>.ts.net address
    # (valid cert, tailnet-only). The official OpenCode app only accepts
    # https pairing links, and 'opencode pair' needs an https URL too.
    # Requires MagicDNS + HTTPS certificates enabled in the Tailscale admin.
    TS_DNS="$(tailscale status --json 2>/dev/null | grep -oE '"DNSName": *"[^"]+"' | head -1 | sed 's/.*: *"//; s/"$//; s/\.$//' || true)"
    if [ -n "$TS_DNS" ] && sudo tailscale serve --bg --https=443 "http://127.0.0.1:$PORT" >/tmp/ts-serve.log 2>&1; then
      TUNNEL_URL="https://$TS_DNS"
      echo "Tailscale Serve address: $TUNNEL_URL (phone must have Tailscale VPN on, same account)"
    elif [ -n "$TS_IP" ]; then
      echo "Tailscale Serve unavailable (enable MagicDNS + HTTPS certs in Tailscale admin for pairing links); using raw address." >&2
      tail -3 /tmp/ts-serve.log >&2 || true
      TUNNEL_URL="http://$TS_IP:$PORT"
      echo "Tailscale address: $TUNNEL_URL (phone must have Tailscale VPN on, same account)"
    fi
  else
    echo "Tailscale join failed; falling back to Cloudflare tunnel." >&2
    tail -5 /tmp/tailscaled.log >&2 || true
  fi
fi

if [ -z "$TUNNEL_URL" ]; then
  if ! command -v cloudflared >/dev/null 2>&1; then
    echo "Installing cloudflared..."
    curl -fsSL -o /tmp/cloudflared \
      https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
    chmod +x /tmp/cloudflared
    CLOUDFLARED=/tmp/cloudflared
  else
    CLOUDFLARED="$(command -v cloudflared)"
  fi
  "$CLOUDFLARED" tunnel --url "http://127.0.0.1:$PORT" >cloudflared.log 2>&1 &
  TUNNEL_PID=$!
  for _ in $(seq 1 30); do
    TUNNEL_URL="$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' cloudflared.log | head -1 || true)"
    [ -n "$TUNNEL_URL" ] && break
    sleep 2
  done
  if [ -z "$TUNNEL_URL" ]; then
    echo "ERROR: tunnel did not start. Log:" >&2
    tail -20 cloudflared.log >&2 || true
    exit 1
  fi
  echo "Tunnel: $TUNNEL_URL"
fi

# --- pairing link -------------------------------------------------------------
PAIR_LINK=""
if [ "$PAIRING_OK" = "1" ]; then
  PAIR_OUT="$(opencode pair --url "$TUNNEL_URL" 2>&1 || true)"
  PAIR_LINK="$(printf '%s' "$PAIR_OUT" | grep -oE 'https://[^[:space:]]+' | head -1 || true)"
  [ -z "$PAIR_LINK" ] && echo "Pairing link generation said: $PAIR_OUT"
fi

# --- publish connection info --------------------------------------------------
# In GitHub Actions this goes to the run summary: PRIVATE REPO ONLY.
# Anyone with the pairing link/password can drive the agent (bash included)
# and spend your OpenCode balance.
{
  echo "## OpenCode session"
  echo ""
  if [ -n "$PAIR_LINK" ]; then
    echo "**Pairing link (one-time, expires in ~5 minutes):** $PAIR_LINK"
    echo ""
    echo "Open it on the phone / paste it into the iOS app quickly."
  else
    echo "Pairing link unavailable; connect manually in the iOS app:"
  fi
  echo ""
  echo "- Server URL: $TUNNEL_URL"
  echo "- Username: opencode"
  if [ "$GENERATED_PASSWORD" = "1" ]; then
    echo "- Password: $OPENCODE_PASSWORD"
  else
    echo "- Password: (the OPENCODE_PASSWORD secret you set)"
  fi
  echo "- Session length: $SESSION_MINUTES minutes, then this machine is deleted."
} | tee session-info.md

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  cat session-info.md >> "$GITHUB_STEP_SUMMARY"
fi

# --- keep alive, refreshing the pairing link ----------------------------------
# Pairing codes are one-time and expire in ~5 minutes, and finding the link
# in the Actions log can take longer than that. So generate a FRESH link
# every 4 minutes and always use the newest one printed. (Manual connect
# with Server URL + username + password above never expires.)
echo "Session live for $SESSION_MINUTES minutes. Cancel the workflow / stop the codespace to end it early."
END=$(( $(date +%s) + SESSION_MINUTES * 60 ))
NEXT_PAIR=$(( $(date +%s) + 240 ))
while [ "$(date +%s)" -lt "$END" ]; do
  if [ -n "$TUNNEL_PID" ] && ! kill -0 "$TUNNEL_PID" 2>/dev/null; then
    echo "Tunnel died; ending session." >&2
    exit 1
  fi
  if [ "$PAIRING_OK" = "1" ] && [ "$(date +%s)" -ge "$NEXT_PAIR" ]; then
    FRESH_LINK="$(opencode pair --url "$TUNNEL_URL" 2>/dev/null | grep -oE 'https://[^[:space:]]+' | head -1 || true)"
    if [ -n "$FRESH_LINK" ]; then
      echo "Fresh pairing link ($(date -u +%H:%M:%S) UTC, use within ~5 minutes): $FRESH_LINK"
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        echo "" >> "$GITHUB_STEP_SUMMARY"
        echo "**Fresh pairing link ($(date -u +%H:%M:%S) UTC):** $FRESH_LINK" >> "$GITHUB_STEP_SUMMARY"
      fi
    fi
    NEXT_PAIR=$(( $(date +%s) + 240 ))
  fi
  sleep 15
done
echo "Session time up."
