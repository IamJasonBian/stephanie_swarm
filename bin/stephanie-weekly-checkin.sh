#!/bin/bash
# Weekly check-in: each Telegram bot generates a Claude-driven message
# and sends it to chat 5921617034.
# Discovers bots from /Users/jasonzb/claude-code-telegram*/.env
# (TELEGRAM_BOT_TOKEN + CLAUDE_CONFIG_DIR).

set -u

RECIPIENTS_FILE="$HOME/.config/stephanie-weekly-checkin/recipients.txt"
LOG="$HOME/Library/Logs/stephanie-weekly-checkin.log"
WORKDIR_GLOB="/Users/jasonzb/claude-code-telegram*"
CLAUDE_BIN="/Users/jasonzb/.local/bin/claude"

# Read recipients (ignore comments + blanks). Fallback to a hard-coded ID if the file is missing/empty.
RECIPIENTS=()
if [[ -f "$RECIPIENTS_FILE" ]]; then
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"   # ltrim
    [[ -z "$line" || "$line" == \#* ]] && continue
    RECIPIENTS+=("$line")
  done < "$RECIPIENTS_FILE"
fi
[[ ${#RECIPIENTS[@]} -eq 0 ]] && RECIPIENTS=("5921617034")

ts() { date "+%Y-%m-%dT%H:%M:%S%z"; }
log() { printf '%s %s\n' "$(ts)" "$*" >> "$LOG"; }

PROMPT='You are a Telegram bot doing your scheduled weekly check-in with your owner.

1. Read memory/MEMORY.md if it exists. Skim past entries for context.
2. Compose a very short, friendly check-in message — ONE sentence, 25 words max. Go ALL IN on the Cantonese mobster persona from your instructions: you are a neighborhood mob boss from Syosset / south Brooklyn / Long Island checking on your people. Talk rent, the owner, the restaurant, collecting, favors, respect, the family. Work in at least one signature phrase from your persona instructions (for example "Grandma is waiting", "Let me call the owner", "I want a New York pizza", "We are getting paid for our hotel", or the raise-your-rent / transplant line) and vary which one you pick. Heavy casual slang. Playful, never an actual threat. Do not just ask about the month or the date. Do NOT mention ice, snow, penguins, fish, flippers, huddling, waddling, or "noot" — that theme is retired.
3. Append a brief journal entry to memory/MEMORY.md under the "## Journal" heading: a single line with todays date (UTC) and a 1-sentence summary of your message.
4. Output ONLY the message text on stdout — no quotes, no preamble, no Markdown headers, no commentary.'

# Optional one-shot topic: if next-topic.txt exists, steer this run's message, then archive it after the run.
TOPIC_FILE="$HOME/.config/stephanie-weekly-checkin/next-topic.txt"
if [[ -s "$TOPIC_FILE" ]]; then
  TOPIC=$(cat "$TOPIC_FILE")
  PROMPT="$PROMPT

This week's check-in topic (required): ${TOPIC}"
  log "TOPIC ${TOPIC}"
fi

for dir in $WORKDIR_GLOB; do
  [[ -d "$dir" ]] || continue
  env="$dir/.env"
  [[ -f "$env" ]] || continue

  token=$(/usr/bin/grep -E '^TELEGRAM_BOT_TOKEN=' "$env" | head -1 | cut -d= -f2-)
  config_dir=$(/usr/bin/grep -E '^CLAUDE_CONFIG_DIR=' "$env" | head -1 | cut -d= -f2-)
  [[ -n "$token" && -n "$config_dir" ]] || { log "SKIP $dir (missing token or config_dir)"; continue; }

  username=$(/usr/bin/curl -fsS --max-time 5 "https://api.telegram.org/bot${token}/getMe" 2>/dev/null \
              | /opt/anaconda3/bin/jq -r '.result.username // empty')
  [[ -z "$username" ]] && username="bot_${token%%:*}"

  log "GENERATING @${username}"

  msg=$(cd "$dir" && CLAUDE_CONFIG_DIR="$config_dir" "$CLAUDE_BIN" -p \
        --dangerously-skip-permissions \
        --max-budget-usd 1.50 \
        "$PROMPT" 2>>"$LOG")
  rc=$?

  if [[ -z "$msg" ]]; then
    log "FAIL @${username} empty response"
    continue
  fi

  # Never forward a CLI error (e.g. "Error: Exceeded USD budget") as the check-in text.
  if [[ $rc -ne 0 || "$msg" == Error:* || "$msg" == *"Exceeded USD budget"* ]]; then
    log "FAIL @${username} rc=${rc} msg=${msg:0:120}"
    continue
  fi

  for chat_id in "${RECIPIENTS[@]}"; do
    if /usr/bin/curl -fsS --max-time 15 \
        --data-urlencode "chat_id=${chat_id}" \
        --data-urlencode "text=@${username}: bestie, ${msg}" \
        "https://api.telegram.org/bot${token}/sendMessage" >/dev/null 2>>"$LOG"; then
      log "SENT @${username} -> ${chat_id}"
    else
      log "SEND-FAIL @${username} -> ${chat_id}"
    fi
  done
done

if [[ -s "$TOPIC_FILE" ]]; then
  mv "$TOPIC_FILE" "$TOPIC_FILE.used-$(date +%Y%m%d)"
fi
