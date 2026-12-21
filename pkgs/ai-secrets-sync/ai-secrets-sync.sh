# Sync LiteLLM and Hermes Agent runtime secrets from a Bitwarden item into
# 0600 env files on Linux (NixOS) and macOS (nix-darwin).
#
# Never prints secret values; only key names and destination paths are logged.

usage() {
  cat <<'EOF'
Usage: ai-secrets-sync [--item <name>] [--target litellm|hermes|all] [--restart]

Fetch KEY=VALUE pairs from a Bitwarden item (custom fields and KEY=VALUE lines
in Notes) and install them with 0600 permissions for LiteLLM and/or Hermes Agent.

Options:
  --item <name>   Bitwarden item name (default: ai-agents-secrets)
  --target <t>    Target to sync: litellm, hermes, or all (default: all)
  --restart       Restart affected services after updating their env file
  -h, --help      Show this help message and exit

Environment:
  BW_SESSION      Existing Bitwarden session token (if unset or empty,
                  runs `bw unlock --raw` interactively)
EOF
}

item="ai-agents-secrets"
target="all"
restart=false

while (($#)); do
  case "$1" in
    --item)
      if (($# < 2)) || [[ -z "$2" ]]; then
        echo "error: --item requires a non-empty value" >&2
        exit 2
      fi
      item="$2"
      shift
      ;;
    --target)
      if (($# < 2)) || [[ -z "$2" ]]; then
        echo "error: --target requires one of: litellm, hermes, all" >&2
        exit 2
      fi
      target="$2"
      shift
      ;;
    --restart)
      restart=true
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "$target" in
  litellm | hermes | all) ;;
  *)
    echo "error: invalid --target '$target' (expected: litellm, hermes, all)" >&2
    exit 2
    ;;
esac

if [[ -z "${BW_SESSION:-}" ]]; then
  BW_SESSION="$(bw unlock --raw)"
  export BW_SESSION
fi

if [[ -z "${BW_SESSION:-}" ]]; then
  echo "error: failed to obtain Bitwarden session token" >&2
  exit 1
fi

tmpdir="$(mktemp -d)"
cleanup() {
  rm -rf "$tmpdir"
}
trap cleanup EXIT
chmod 0700 "$tmpdir"
umask 077

item_json="$tmpdir/item.json"
litellm_tmp="$tmpdir/litellm.env"
hermes_tmp="$tmpdir/hermes.env"

echo "Syncing Bitwarden vault..."
bw sync --session "$BW_SESSION" >/dev/null

echo "Fetching Bitwarden item '$item'..."
if ! bw get item "$item" --session "$BW_SESSION" >"$item_json"; then
  echo "error: failed to fetch Bitwarden item '$item'" >&2
  exit 1
fi

# Warn on any multiline custom field values (key name only, never value).
while IFS= read -r bad_key; do
  echo "warning: skipping multiline custom field '$bad_key'" >&2
done < <(
  jq -r '
    .fields // [] | .[]
    | select((.name | type) == "string" and (.value | type) == "string")
    | (.name | sub("^[ \t]+"; "") | sub("[ \t]+$"; "")) as $k
    | select(($k | test("^[A-Z_][A-Z0-9_]*$")) and (.value | contains("\n")))
    | $k
  ' "$item_json"
)

extract_env() {
  local pattern="$1"
  local out_file="$2"

  jq -r --arg pattern "$pattern" '
    def trim: sub("^[ \t]+"; "") | sub("[ \t]+$"; "");
    def strip_matching_quotes:
      if length >= 2 and (
        (startswith("\"") and endswith("\"")) or
        (startswith("\u0027") and endswith("\u0027"))
      ) then .[1:-1] else . end;
    def fmt_value:
      if test("^[A-Za-z0-9._:/@+=~%,-]+$") then .
      elif (contains("\u0027") | not) then "\u0027" + . + "\u0027"
      else "\"" + (gsub("\\\\"; "\\\\") | gsub("\""; "\\\"")) + "\""
      end;

    [
      (.fields // [] | .[]
        | select((.name | type) == "string" and (.value | type) == "string")
        | { key: (.name | trim), value: (.value | rtrimstr("\r")) }
        | select(
            (.key | test("^[A-Z_][A-Z0-9_]*$"))
            and (.value | length > 0)
            and (.value | contains("\n") | not)
          )
      ),
      (.notes // "" | split("\n") | .[]
        | rtrimstr("\r") | trim
        | select(length > 0 and (startswith("#") | not))
        | (index("=")) as $idx
        | select($idx != null)
        | {
            key: (.[:$idx] | trim),
            value: (.[($idx + 1):] | trim | strip_matching_quotes)
          }
        | select((.key | test("^[A-Z_][A-Z0-9_]*$")) and (.value | length > 0))
      )
    ]
    | reduce .[] as $entry ({}; .[$entry.key] = $entry.value)
    | to_entries
    | sort_by(.key)
    | .[]
    | select(.key | test($pattern))
    | "\(.key)=\(.value | fmt_value)"
  ' "$item_json" >"$out_file"
}

print_keys() {
  local file="$1"
  while IFS= read -r line; do
    printf '  - %s\n' "${line%%=*}"
  done <"$file"
}

os="$(uname -s)"
litellm_pattern='^(GEMINI_API_KEY|OPENROUTER_API_KEY|OPENCODE_API_KEY|GROQ_API_KEY|NARAROUTER_API_KEY|TOKENROUTER_API_KEY|ZENMUX_API_KEY|LITELLM_MASTER_KEY)$'
hermes_pattern='^(TELEGRAM_BOT_TOKEN|TELEGRAM_ALLOWED_USERS|WHATSAPP_.*|HERMES_DASHBOARD_.*|API_SERVER_KEY)$'

litellm_updated=false
hermes_updated=false

if [[ "$target" == "litellm" || "$target" == "all" ]]; then
  extract_env "$litellm_pattern" "$litellm_tmp"
  if [[ ! -s "$litellm_tmp" ]]; then
    echo "litellm: no matching keys found in '$item', skipping."
  elif [[ "$os" == "Linux" ]]; then
    dest="/var/lib/litellm/secrets.env"
    if sudo mkdir -p /var/lib/litellm && sudo install -m 0600 "$litellm_tmp" "$dest"; then
      echo "litellm: wrote $dest with keys:"
      print_keys "$litellm_tmp"
      litellm_updated=true
    else
      echo "litellm: warning: failed to write $dest (sudo required), skipping." >&2
    fi
  elif [[ "$os" == "Darwin" ]]; then
    dest="$HOME/Library/Application Support/litellm/secrets.env"
    mkdir -p "$HOME/Library/Application Support/litellm"
    install -m 0600 "$litellm_tmp" "$dest"
    echo "litellm: wrote $dest with keys:"
    print_keys "$litellm_tmp"
    litellm_updated=true
  else
    echo "litellm: unsupported OS '$os', skipping." >&2
  fi
fi

if [[ "$target" == "hermes" || "$target" == "all" ]]; then
  if [[ "$os" == "Darwin" ]]; then
    if [[ "$target" == "hermes" ]]; then
      echo "hermes: Hermes gateway runs on legion; skipping on macOS."
    fi
  elif [[ "$os" == "Linux" ]]; then
    if [[ "$target" == "hermes" || -d /var/lib/hermes ]]; then
      extract_env "$hermes_pattern" "$hermes_tmp"
      if [[ ! -s "$hermes_tmp" ]]; then
        echo "hermes: no matching keys found in '$item', skipping."
      else
        dest="/var/lib/hermes/secrets.env"
        owner="${USER:-$(id -un)}"
        if sudo mkdir -p /var/lib/hermes && sudo install -o "$owner" -g users -m 0600 "$hermes_tmp" "$dest"; then
          echo "hermes: wrote $dest with keys:"
          print_keys "$hermes_tmp"
          hermes_updated=true
        else
          echo "hermes: warning: failed to write $dest (sudo required), skipping." >&2
        fi
      fi
    else
      echo "hermes: /var/lib/hermes does not exist, skipping."
    fi
  else
    echo "hermes: unsupported OS '$os', skipping." >&2
  fi
fi

if [[ "$restart" == "true" ]]; then
  if [[ "$litellm_updated" == "true" ]]; then
    if [[ "$os" == "Linux" ]]; then
      echo "Restarting litellm.service..."
      sudo systemctl restart litellm.service
    elif [[ "$os" == "Darwin" ]]; then
      echo "Restarting org.nixos.litellm..."
      launchctl kickstart -k "gui/$(id -u)/org.nixos.litellm"
    fi
  fi
  if [[ "$hermes_updated" == "true" && "$os" == "Linux" ]]; then
    echo "Restarting hermes-gateway.service..."
    sudo systemctl try-restart hermes-gateway.service
  fi
fi
