#!/usr/bin/env bash

# Require root privilege
[[ "$EUID" -ne '0' ]] && echo "Error:This script must be run as root!" && exit 1

# Help
help() {
  cat <<EOF
 Usage:
   bash api.sh
    -h/--help                  help
    -f/--file string           Account info / MASQUE config file (requires parameter)
    -r/--register              Register a WireGuard account
    -t/--token string          Register with a Zero Trust team token (requires parameter)
    -d/--device                Get the devices information and plus traffic quota
    -a/--app                   Fetch App information
    -b/--bind                  Get the account binding devices
    -n/--name string           Set or change the device name (requires parameter)
    -l/--license string        Change the license (requires parameter)
    -u/--unbind                Unbind a device from the account
    -c/--cancle                Cancel the account
    -i/--id                    Show the client id and reserved
    -o/--organization string   Team Organization (requires parameter)
    -e/--email string          Team Email (requires parameter)
    -m/--masque-register       Register a MASQUE device
    -s/--masque-enroll         Re-enroll an existing MASQUE device to refresh its key, name and tunnel config (requires device token)
    -p/--device-name string    Set device name when registering or enrolling (requires parameter)
    -k/--regen-key             Force regenerate key pair during enroll/update

 Examples:
   # Register
   bash api.sh --register
   bash api.sh --register --name <device name>
   bash api.sh --register --token <team token> --name <device name>

   # Register with MASQUE
   bash api.sh --masque-register
   bash api.sh --masque-register --name <device name>
   bash api.sh --masque-register --token <team token> --name <device name>

   # Enroll / update an existing MASQUE device
   bash api.sh --masque-enroll --file config.json
   bash api.sh --masque-enroll --name <device name> --file config.json
   bash api.sh --masque-enroll --regen-key --file config.json

   # Device information
   bash api.sh --device --file config.json
   bash api.sh --app --file config.json
   bash api.sh --bind --file config.json
   bash api.sh --id --file config.json

   # Device management
   bash api.sh --name <device name> --file config.json
   bash api.sh --license <license> --file config.json
   bash api.sh --unbind --file config.json
   bash api.sh --cancle --file config.json

   # Zero Trust team token
   bash api.sh --organization <organization> --email <email>
   bash api.sh --organization <organization> --email <email> --token <team token>

EOF
}

# ====== Cloudflare WARP client API configuration ======
# Centralized so an upstream client-version change only needs one edit.
CF_API_BASE="https://api.cloudflareclient.com/v0a5641"
CF_CLIENT_VERSION="a-6.38.9-5641"
CF_USER_AGENT="1.1.1.1/6.38.9-5641 (Android 16.0.0)"

# ====== MASQUE SNI ======
CONSUMER_MASQUE_SNI="consumer-masque.cloudflareclient.com"
ZERO_TRUST_MASQUE_SNI="zt-masque.cloudflareclient.com"

# ====== HTTP helper: curl preferred, wget fallback ======
req() {
  # curl takes priority
  if command -v curl >/dev/null 2>&1; then
    curl "$@"
    return $?
  fi

  # wget fallback: translate the curl options used in this script into wget
  url= method= post_data= timeout= o=
  merge_stderr=0 spider=0
  w=( -q --no-check-certificate )

  while [[ $# -gt 0 ]]; do
    o="$1"
    case "$o" in
      --silent|-s|-S|--tlsv1.3|-L|--location|-sSL) : ;;
      -m*) timeout="${o#-m}" ;;
      --max-time) timeout="${2:-}"; shift ;;
      --request) method="${2:-}"; shift ;;
      --data|--data-raw|--data-binary) post_data="${2:-}"; shift ;;
      --header|-H) w+=( --header="${2:-}" ); shift ;;
      --head|-I) spider=1; w+=( --server-response ); merge_stderr=1 ;;
      --include|-i) w+=( --server-response ); merge_stderr=1 ;;
      --spider) spider=1 ;;
      *)
        if [[ "$o" == http* ]]; then
          url="$o"
        else
          w+=( "$o" )
        fi
        ;;
    esac
    shift
  done

  [[ -z "$url" ]] && return 1
  [[ -n "$timeout" ]] && w+=( --timeout="$timeout" )

  # send the response body to stdout unless this is a headers-only request
  (( spider )) || w+=( -O - )

  if [[ -n "$post_data" ]]; then
    if [[ -n "$method" ]]; then
      w+=( --method="$method" --body-data="$post_data" )
    else
      # curl --data/--data-raw defaults to POST
      w+=( --post-data="$post_data" )
    fi
  elif [[ -n "$method" ]]; then
    w+=( --method="$method" )
  fi

  w+=( "$url" )

  if (( merge_stderr )); then
    # wget prints response headers to stderr; merge them so the caller's
    # awk/grep pipelines (which expect headers on stdout) keep working
    wget "${w[@]}" 2>&1
  else
    wget "${w[@]}"
  fi
}

# ====== JSON helper: pure-bash/awk JSON pretty printer ======
# Validate JSON on stdin (0 = valid, 1 = invalid) without any external tool
json_is_valid() {
  awk 'BEGIN{in_str=0;ob=0;cb=0;oa=0;ca=0;top=0}
    {
      len=length($0);
      for(i=1;i<=len;i++){
        c=substr($0,i,1);
        if(in_str){
          if(c=="\\"){i++} else if(c=="\""){in_str=0}
          continue
        }
        if(c=="\""){in_str=1;continue}
        if(c=="{"){ob++;top=1}
        else if(c=="}"){cb++}
        else if(c=="["){oa++;top=1}
        else if(c=="]"){ca++}
      }
      if(in_str) exit 1
    }
    END{if(in_str||ob!=cb||oa!=ca||top==0) exit 1; else exit 0}'
}

# Handles strings, collapses whitespace, indents object/array nesting 2 spaces per level
json_pretty() {
  awk 'BEGIN{in_str=0;depth=0;ind="  "}
    {
      len=length($0);
      for(i=1;i<=len;i++){
        c=substr($0,i,1);
        if(in_str){
          printf "%s", c;
          if(c=="\\"){ i++; printf "%s", substr($0,i,1) }
          else if(c=="\""){ in_str=0 }
          continue
        }
        if(c=="\"" ){ in_str=1; printf "%s", c; continue }
        if(c==" " || c=="\t" || c=="\r"){ continue }
        if(c=="{" || c=="["){
          printf "%s\n", c;
          depth++;
          for(d=0;d<depth;d++) printf "%s", ind;
          continue
        }
        if(c=="}" || c=="]"){
          printf "\n";
          depth--; if(depth<0) depth=0;
          for(d=0;d<depth;d++) printf "%s", ind;
          printf "%s", c;
          continue
        }
        if(c==","){
          printf "%s\n", c;
          for(d=0;d<depth;d++) printf "%s", ind;
          continue
        }
        if(c==":"){
          printf ": ";
          continue
        }
        printf "%s", c
      }
      print ""
    }' | sed '/^[[:space:]]*$/d'
}

# ====== JSON helper: escape a string for direct JSON embedding ======
json_escape() {
  local value="$1"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=${value//$'\n'/\\n}
  value=${value//$'\r'/\\r}
  value=${value//$'\t'/\\t}
  printf '%s' "$value"
}

# ====== MASQUE Key generation helpers ======
generate_private_key() {
  PRIVATE_KEY=$(openssl ecparam -name prime256v1 -genkey -noout -outform DER | base64 --wrap=0)
}

derive_public_key() {
  PUBLIC_KEY=$(echo "$PRIVATE_KEY" | base64 -d | \
    openssl ec -inform DER -pubout -outform DER 2>/dev/null | base64 --wrap=0)
}

generate_device_ids() {
  # Use the same secure Base32-style charset as the Worker implementation and
  # avoid relying on a specific base32(1) implementation.
  INSTALL_ID=$(LC_ALL=C tr -dc 'a-z2-7' </dev/urandom | head -c 22)
  FCM_TOKEN=$(LC_ALL=C tr -dc 'a-z2-7' </dev/urandom | head -c 22)
}

# ====== MASQUE Process API Response ======
process_registration_response() {
  response=$1

  # Extract JSON fields
  ID=$(echo "$response" | awk -F '"' '/"id":/{print $4; exit}')

  if [ -z "$ID" ] || [ "$ID" = "null" ]; then
    echo "Error: Failed to extract ID from response" >&2
    exit 1
  fi

  LICENSE=$(echo "$response" | awk -F '"' '/"license":/{print $4}')
  IPV4=$(echo "$response" | sed -n 's/.*"v4":"\([^"]*\)".*/\1/p')
  IPV6=$(echo "$response" | sed -n 's/.*"v6":"\([^"]*\)".*/\1/p')
  ENDPOINT_V4=$(echo "$response" | sed -n 's/.*"endpoint":{[^}]*"v4":"\([^"]*\)".*/\1/p' | sed -E 's/:([0-9]+)?$//')
  ENDPOINT_V6=$(echo "$response" | sed -n 's/.*"endpoint":{[^}]*"v6":"\([^"]*\)".*/\1/p' | sed -E 's/^\[(.*)\]:[0-9]+$/\1/')
  ENDPOINT_PUB_KEY=$(echo "$response" | awk -F '"' '/"public_key":/{print $4}')

  # Build new JSON config file
  cat > "$CONFIG_FILE" <<EOF
{
  "private_key": "$PRIVATE_KEY",
  "endpoint_v4": "$ENDPOINT_V4",
  "endpoint_v6": "$ENDPOINT_V6",
  "endpoint_pub_key": "$ENDPOINT_PUB_KEY",
  "license": "$LICENSE",
  "id": "$ID",
  "access_token": "$ACCESS_TOKEN",
  "ipv4": "$IPV4",
  "ipv6": "$IPV6"
}
EOF

  echo "Config saved to $CONFIG_FILE" >&2
  cat "$CONFIG_FILE"
}

# ====== Compute reserved from client_id ======
# The client_id is a base64 encoded string, reserved is the byte value of each byte.
# Read with a NUL delimiter so zero bytes are preserved wherever they occur.
# Usage: compute_reserved <client_id>  ->  prints the reserved array on stdout
compute_reserved() {
  local CLIENT_ID="$1"

  if [ -z "$CLIENT_ID" ] || [ "$CLIENT_ID" = "null" ]; then
    return 1
  fi

  local LC_ALL=C
  local c value
  local -i first=1

  printf '['
  while IFS= read -r -d '' -n 1 c; do
    if [ -z "$c" ]; then
      value=0
    else
      printf -v value '%d' "'$c"
      # glibc may report the byte as a negative value and musl encodes
      # it as a 0xdf80-0xdfff code unit; both normalize to the byte.
      value=$((value & 255))
    fi
    if (( first )); then
      first=0
    else
      printf ', '
    fi
    printf '%d' "$value"
  done < <(printf '%s' "$CLIENT_ID" | base64 -d 2>/dev/null)
  printf ']'
}

# ====== MASQUE Common logic ======
# A managed Zero Trust device is identified by managed/organization fields in
# the account object or at the top level of the response.
is_zero_trust_device() {
  local response="$1"
  echo "$response" | grep -qE '"account"[[:space:]]*:[[:space:]]*\{[^}]*"(managed|organization)"[[:space:]]*:[[:space:]]*"[^"]+"' \
    || echo "$response" | grep -qE '"(managed|organization)"[[:space:]]*:[[:space:]]*"[^"]+"'
}

update_and_save_config() {
  base_response=$1

  ID=$(echo "$base_response" | awk -F '"' '/"id":/{print $4; exit}')
  ACCESS_TOKEN=$(echo "$base_response" | tr -d '\n' | grep -oE '"(token|access_token)"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4)

  # Enroll (PATCH /reg/<id>) authenticates with the device access token that
  # was issued by the original registration. Managed Zero Trust registrations
  # do not expose it, so fail locally instead of sending an empty Bearer.
  if [ "$ACTION" = "enroll" ] && { [ -z "$ACCESS_TOKEN" ] || [ "$ACCESS_TOKEN" = "null" ]; }; then
    echo "Error: Missing device access token in config file; cannot enroll." >&2
    echo "Hint: The token is only returned by the initial registration response." >&2
    echo "Hint: For Zero Trust, read api_token from the official client /var/lib/cloudflare-warp/reg.json and save it as token or access_token." >&2
    exit 1
  fi

  # A direct MASQUE registration already returns the MASQUE configuration, so
  # no follow-up PATCH is needed. Managed Zero Trust accounts do not have a
  # device-level warp_enabled field; their tunnel state is controlled by the
  # organization profile, so keep the server response exactly as it is.
  if [ "$ACTION" = "register" ] \
    && echo "$base_response" | grep -q '"tunnel_type"[[:space:]]*:[[:space:]]*"masque"' \
    && { echo "$base_response" | grep -qE '"(managed|organization)"[[:space:]]*:[[:space:]]*"[^"]+"' \
      || echo "$base_response" | grep -q '"warp_enabled"'; }; then
    local REGISTER_CLIENT_ID REGISTER_RESERVED
    REGISTER_CLIENT_ID=$(grep -oE '"client_id"[[:space:]]*:[[:space:]]*"[^"]*"' <<<"$base_response" | head -1 | cut -d\" -f4)
    REGISTER_RESERVED=$(compute_reserved "$REGISTER_CLIENT_ID")
    if [ -n "$REGISTER_RESERVED" ] && ! grep -q '"reserved"' <<<"$base_response"; then
      base_response=$(sed -E "s|\"client_id\":\"[^\"]*\"|&,\"reserved\":$REGISTER_RESERVED|" <<<"$base_response")
    fi
    # Insert private_key right after key, matching the WireGuard layout.
    if [ -n "$PRIVATE_KEY" ] && ! grep -q '"private_key"' <<<"$base_response"; then
      base_response=$(sed -E "s|(\"key\":\"[^\"]*\")|\1,\"private_key\":\"$PRIVATE_KEY\"|" <<<"$base_response")
    fi
    # Append the MASQUE SNI, distinguishing managed Zero Trust from consumer.
    local REGISTER_SNI="$CONSUMER_MASQUE_SNI"
    if is_zero_trust_device "$base_response"; then
      REGISTER_SNI="$ZERO_TRUST_MASQUE_SNI"
    fi
    base_response="${base_response%\}},\"sni\":\"$REGISTER_SNI\"}"
    FORMATTED_RESPONSE=$(echo "$base_response" | json_pretty)
    if [ -n "$CONFIG_FILE" ]; then
      [ ! -d "$(dirname "$CONFIG_FILE")" ] && mkdir -p "$(dirname "$CONFIG_FILE")"
      echo "$FORMATTED_RESPONSE" > "$CONFIG_FILE"
      cat "$CONFIG_FILE"
    else
      echo "$FORMATTED_RESPONSE"
    fi
    return 0
  fi

  # Check if enroll without forced key regeneration
  if [ "$ACTION" = "enroll" ] && [ "$REGEN_KEY" = false ] && [ -n "$PRIVATE_KEY" ]; then
    # During enroll, reuse existing PRIVATE_KEY if not forced to regenerate
    if [ -z "$PUBLIC_KEY" ]; then
      derive_public_key
    fi
  else
    # Other cases (register or forced regeneration)
    if [ "$REGEN_KEY" = true ]; then
      echo "Generating new key pair..." >&2
      generate_private_key
      derive_public_key
    else
      if [ -n "$PRIVATE_KEY" ]; then
        if [ -z "$PUBLIC_KEY" ]; then
          derive_public_key
        fi
      else
        PRIVATE_KEY=$(echo "$base_response" | tr -d '\n' | sed -E 's/.*"private_key": *"([^"]*)".*/\1/')
        if [ -z "$PRIVATE_KEY" ] || [ "$PRIVATE_KEY" = "null" ]; then
          echo "No existing private key found, generating new one..." >&2
          generate_private_key
        fi
        derive_public_key
      fi
    fi
  fi

  REQUEST_DATA="{\"key\":\"$PUBLIC_KEY\",\"key_type\":\"secp256r1\",\"tunnel_type\":\"masque\""
  if [ -n "$DEVICE_NAME" ]; then
    REQUEST_DATA+=",\"name\":\"$(json_escape "$DEVICE_NAME")\""
  fi
  REQUEST_DATA+="}"

  RESPONSE=$(req --silent --request PATCH "$CF_API_BASE/reg/$ID" \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header "Content-Type: application/json; charset=UTF-8" \
    --header "Authorization: Bearer $ACCESS_TOKEN" \
    --data "$REQUEST_DATA")

  if ! json_is_valid <<<"$RESPONSE"; then
    echo "Error: API response not valid JSON" >&2
    echo "$RESPONSE" >&2; exit 1
  fi
  if echo "$RESPONSE" | grep -q '"error"'; then
    echo "Error during update:" >&2
    echo "$RESPONSE" | json_pretty >&2; exit 1
  fi

  # Insert private_key after key, and access_token, then pretty-print
  RESPONSE=$(sed -E -e "s|(\"key\":\"[^\"]*\")|\1,\"private_key\":\"$PRIVATE_KEY\"|" \
    -e "s|(\"id\":\"[^\"]*\")|\1,\"token\":\"$ACCESS_TOKEN\"|" <<<"$RESPONSE")
  # Insert reserved computed from client_id, the API omits it
  local CLIENT_ID=$(grep -oE '"client_id"[[:space:]]*:[[:space:]]*"[^"]*"' <<<"$RESPONSE" | head -1 | cut -d\" -f4)
  local RESERVED=$(compute_reserved "$CLIENT_ID")
  if [ -n "$RESERVED" ] && ! grep -q '"reserved"' <<<"$RESPONSE"; then
    RESPONSE=$(sed -E "s|\"client_id\":\"[^\"]*\"|&,\"reserved\":$RESERVED|" <<<"$RESPONSE")
  fi

  # Append the MASQUE SNI, distinguishing managed Zero Trust from consumer.
  local ENROLL_SNI="$CONSUMER_MASQUE_SNI"
  if is_zero_trust_device "$RESPONSE"; then
    ENROLL_SNI="$ZERO_TRUST_MASQUE_SNI"
  fi
  RESPONSE="${RESPONSE%\}},\"sni\":\"$ENROLL_SNI\"}"

  FORMATTED_RESPONSE=$(echo "$RESPONSE" | json_pretty)

  # Save to file if CONFIG_FILE is set
  if [ -n "$CONFIG_FILE" ]; then
    [ ! -d "$(dirname "$CONFIG_FILE")" ] && mkdir -p $(dirname "$CONFIG_FILE")
    echo "$FORMATTED_RESPONSE" > "$CONFIG_FILE"
    cat $CONFIG_FILE
  else
    echo "$FORMATTED_RESPONSE"
  fi
}

# ====== MASQUE Register ======
masque_register_account() {
  # Register directly with the P-256 key. The response contains the MASQUE
  # tunnel configuration, so no separate WireGuard registration step and no
  # follow-up enrollment request are required.
  generate_private_key
  derive_public_key
  generate_device_ids

  local REGISTER_DATA="{\"key\":\"$PUBLIC_KEY\",\"install_id\":\"$INSTALL_ID\",\"fcm_token\":\"$FCM_TOKEN\",\"type\":\"Android\",\"locale\":\"en-US\",\"key_type\":\"secp256r1\",\"tunnel_type\":\"masque\""
  # Managed Zero Trust accounts have no device-level warp_enabled switch; their
  # tunnel state is controlled by the organization profile, so do not send it.
  if [ -z "$TEAM_TOKEN" ]; then
    REGISTER_DATA+=",\"warp_enabled\":true"
  fi
  if [ -n "$DEVICE_NAME" ]; then
    REGISTER_DATA+=",\"name\":\"$(json_escape "$DEVICE_NAME")\""
  fi
  REGISTER_DATA+="}"

  RESPONSE=$(req --silent --request POST "$CF_API_BASE/reg" \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header "Content-Type: application/json" \
    --header "Cf-Access-Jwt-Assertion: $(sed 's/.*?token=//' <<<"$TEAM_TOKEN")" \
    --data "$REGISTER_DATA")

  if ! json_is_valid <<<"$RESPONSE"; then
    echo "Error: API response not valid JSON" >&2
    echo "$RESPONSE" >&2; exit 1
  fi
  if echo "$RESPONSE" | grep -q '"error"'; then
    echo "Error during registration:" >&2
    echo "$RESPONSE" | json_pretty >&2; exit 1
  fi

  update_and_save_config "$RESPONSE"
}

# ====== MASQUE Enroll ======
masque_enroll_account() {
  if [ ! -f "$CONFIG_FILE" ]; then
    echo "Config file not found. Please register first." >&2
    exit 1
  fi

  BASE_RESPONSE=$(cat "$CONFIG_FILE")
  PRIVATE_KEY=$(echo "$BASE_RESPONSE" | awk -F '"' '/"private_key"/{print $4}')
  if [ -z "$PRIVATE_KEY" ] || [ "$PRIVATE_KEY" = "null" ]; then
    echo "Error: Private key not found in config file. Please check if it is valid." >&2
    exit 1
  fi

  if [ "$REGEN_KEY" = false ]; then
    derive_public_key
  else
    echo "Generating new key pair..." >&2
    generate_private_key
    derive_public_key
  fi

  update_and_save_config "$BASE_RESPONSE"
}

# Fetch account information
fetch_account_information() {
  if [ -s "$REGISTER_PATH" ]; then
    if grep -q 'xml version' $REGISTER_PATH; then
      ID=$(grep 'correlation_id' $REGISTER_PATH | sed "s#.*>\(.*\)<.*#\1#")
      TOKEN=$(grep 'warp_token' $REGISTER_PATH | sed "s#.*>\(.*\)<.*#\1#")
      CLIENT_ID=$(grep 'client_id' $REGISTER_PATH | sed "s#.*client_id&quot;:&quot;\([^&]\{4\}\)&.*#\1#")

    elif grep -q 'client_id' $REGISTER_PATH; then
      ID=$(awk -F '"' '/"id"/ {print $4; exit}' "$REGISTER_PATH")
      TOKEN=$(awk -F '"' '/"(token|access_token)"/ {print $4; exit}' "$REGISTER_PATH")
      CLIENT_ID=$(awk -F '"' '/client_id/ {print $4; exit}' "$REGISTER_PATH")

    elif grep -q 'registration_id' $REGISTER_PATH; then
      ID=$(sed 's/.*registration_id":"\([^"]\+\)".*/\1/' "$REGISTER_PATH")
      TOKEN=$(sed 's/.*api_token":"\([^"]\+\)".*/\1/' "$REGISTER_PATH")

    elif grep -q 'access_token' $REGISTER_PATH; then
      ID=$(awk -F"'" '/device_id/ {print $2; exit}' "$REGISTER_PATH")
      TOKEN=$(awk -F"'" '/access_token/ {print $2; exit}' "$REGISTER_PATH")

    elif grep -q 'PrivateKey' $REGISTER_PATH; then
      ID=$(awk '/^Device/ {print $NF; exit}' "$REGISTER_PATH")
      TOKEN=$(awk '/^Token/ {print $NF; exit}' "$REGISTER_PATH")

    else
      echo " There is no registered account information, please check the content. " && exit 1
    fi
  else
    read -rp " Input device id: " ID
    i=5
    until [[ "$ID" =~ ^(t\.)?[A-F0-9a-f]{8}-[A-F0-9a-f]{4}-[A-F0-9a-f]{4}-[A-F0-9a-f]{4}-[A-F0-9a-f]{12}$ ]]; do
      ((i--)) || true
      [ "$i" = 0 ] && echo " Input errors up to 5 times. The script is aborted. " && exit 1 || read -rp " Device id should be 36 or 38 characters, please re-enter (${i} times remaining): " ID
    done

    read -rp " Input api token: " TOKEN
    i=5
    until [[ "$TOKEN" =~ ^[A-F0-9a-f]{8}-[A-F0-9a-f]{4}-[A-F0-9a-f]{4}-[A-F0-9a-f]{4}-[A-F0-9a-f]{12}$ ]]; do
      ((i--)) || true
      [ "$i" = 0 ] && echo " Input errors up to 5 times. The script is aborted. " && exit 1 || read -rp " Api token should be 36 characters, please re-enter (${i} times remaining): " TOKEN
    done
  fi
}

# Output account information, save to file if REGISTER_PATH is set
output_account() {
  if [ -n "$REGISTER_PATH" ]; then
    [ ! -d "$(dirname "$REGISTER_PATH")" ] && mkdir -p $(dirname "$REGISTER_PATH")
    echo "$ACCOUNT" >$REGISTER_PATH 2>&1
    cat $REGISTER_PATH
  else
    echo "$ACCOUNT"
  fi
}

# Register WARP account
register_account() {
  if [ -x "$(type -p wg)" ]; then
    PRIVATE_KEY=$(wg genkey)
    PUBLIC_KEY=$(wg pubkey <<<"$PRIVATE_KEY")
  elif [[ -x "$(type -p openssl)" && -x "$(type -p base64)" ]]; then
    KEY_DER=$(openssl genpkey -algorithm X25519 -outform DER | base64 | tr -d '\n')
    PRIVATE_KEY=$(echo -n "$KEY_DER" | base64 -d | tail -c 32 | base64 | tr -d '\n')
    PUBLIC_KEY=$(echo -n "$KEY_DER" | base64 -d | openssl pkey -inform DER -pubout -outform DER | tail -c 32 | base64 | tr -d '\n')
  elif [[ -x "$(type -p openssl)" && -x "$(type -p xxd)" && -x "$(type -p base64)" ]]; then
    KEY_PAIR=$(openssl genpkey -algorithm X25519 | openssl pkey -text -noout)
    PRIVATE_KEY=$(echo $KEY_PAIR | sed 's/.*priv:\(.*\)pub.*/\1/; s/ //g' | xxd -r -p | base64)
    PUBLIC_KEY=$(echo $KEY_PAIR | sed 's/.*pub://; s/ //g'| xxd -r -p | base64)
  else
    WG_API=$(req -m5 -sSL "https://warp.cloudflare.now.cc/?run=key&format=yaml")
    PRIVATE_KEY=$(awk 'NR==2 {print $2}' <<<"$WG_API")
    PUBLIC_KEY=$(awk 'NR==1 {print $2}' <<<"$WG_API")
  fi

  if grep -q . <<<"$PRIVATE_KEY" && grep -q . <<<"$PUBLIC_KEY"; then
    INSTALL_ID=$(LC_ALL=C tr -dc 'a-z2-7' </dev/urandom | head -c 22)
    FCM_TOKEN="${INSTALL_ID}:APA91b$(LC_ALL=C tr -dc 'a-z2-7' </dev/urandom | head -c 134)"

    until grep -q 'account' <<<"$ACCOUNT"; do
      [ "$ACCOUNT" = 'error code: 1015' ] && sleep 10
      local REGISTER_DATA="{\"key\":\"$PUBLIC_KEY\",\"install_id\":\"$INSTALL_ID\",\"fcm_token\":\"$FCM_TOKEN\",\"tos\":\"$(date +"%Y-%m-%dT%H:%M:%S.000Z")\",\"model\":\"PC\",\"serial_number\":\"$INSTALL_ID\",\"locale\":\"en-US\",\"os_version\":\"16.0.0\",\"key_type\":\"curve25519\",\"tunnel_type\":\"wireguard\""
      # Managed Zero Trust accounts have no device-level warp_enabled switch;
      # their tunnel state is controlled by the organization profile.
      if [ -z "$TEAM_TOKEN" ]; then
        REGISTER_DATA+=",\"warp_enabled\":true"
      fi
      if [ -n "$DEVICE_NAME" ]; then
        REGISTER_DATA+=",\"name\":\"$(json_escape "$DEVICE_NAME")\""
      fi
      REGISTER_DATA+="}"
      ACCOUNT=$(req --request POST "$CF_API_BASE/reg" \
        --silent \
        --location \
        --tlsv1.3 \
        --header "User-Agent: $CF_USER_AGENT" \
        --header "CF-Client-Version: $CF_CLIENT_VERSION" \
        --header 'Content-Type: application/json' \
        --header "Cf-Access-Jwt-Assertion: $(sed 's/.*?token=//' <<<"$TEAM_TOKEN")" \
        --data "$REGISTER_DATA")
    done

    CLIENT_ID=$(grep -oE '"client_id"[[:space:]]*:[[:space:]]*"[^"]*"' <<<"$ACCOUNT" | head -1 | cut -d\" -f4)
    RESERVED=$(compute_reserved "$CLIENT_ID")

    # 1. Flatten the network response to a single-line compact JSON
    ACCOUNT=$(tr -d '\r\n' <<<"$ACCOUNT")

    # 2. Insert private_key in one pass; also add reserved computed from client_id
    ACCOUNT=$(sed -E \
      -e "s|\"key\":\"[^\"]*\"|&,\"private_key\":\"$PRIVATE_KEY\"|" \
      -e "s|\"client_id\":\"[^\"]*\"|&,\"reserved\":$RESERVED|" \
      <<<"$ACCOUNT")

    # 3. Pretty-print with json_pretty and output
    ACCOUNT=$(json_pretty 2>&1 <<<"$ACCOUNT")
  fi

  grep -q 'error' <<<"$ACCOUNT" && echo " Failed to register an account. " && exit 1
  output_account

  exit 0
}

# Get device information
device_information() {
  [ "$#" = 2 ] && ID="$1" && TOKEN="$2"
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  if [ -z "$TOKEN" ] || [ "$TOKEN" = "null" ]; then
    echo "Error: Missing device access token for this device." >&2
    echo "Hint: Managed Zero Trust devices do not expose a device token for /reg operations." >&2
    return 1
  fi

  RESPONSE=$(req --request GET "$CF_API_BASE/reg/${ID}" \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}")

  # 1. Extract client_id and compute reserved
  CLIENT_ID=$(grep -oE '"client_id"[[:space:]]*:[[:space:]]*"[^"]*"' <<<"$RESPONSE" | head -1 | cut -d\" -f4)
  RESERVED=$(compute_reserved "$CLIENT_ID")

  # 2. Read private_key from config file if available
  PRIVATE_KEY=""
  if [ -f "$CONFIG_FILE" ]; then
    PRIVATE_KEY=$(awk -F '"' '/"private_key"/{print $4; exit}' "$CONFIG_FILE")
  fi

  # 3. Insert private_key after key, reserved and token, then pretty-print
  RESPONSE=$(sed -E \
    -e "s|(\"key\":\"[^\"]*\")|\1,\"private_key\":\"$PRIVATE_KEY\"|" \
    -e "s|\"client_id\":\"[^\"]*\"|&,\"reserved\":$RESERVED|" \
    -e "s|(\"id\":\"[^\"]*\")|\1,\"token\":\"$TOKEN\"|" \
    <<<"$RESPONSE")
  echo "$RESPONSE" | json_pretty
}

# Get app information
app_information() {
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  req --request GET "$CF_API_BASE/client_config" \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}" |
    json_pretty
}

# List bound devices
account_binding_devices() {
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  if [ -z "$TOKEN" ] || [ "$TOKEN" = "null" ]; then
    echo "Error: Missing device access token for this device." >&2
    echo "Hint: Managed Zero Trust devices do not expose a device token for /reg operations." >&2
    return 1
  fi

  req --request GET "$CF_API_BASE/reg/${ID}/account/devices" \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}" |
    json_pretty
}

# Change device name
change_device_name() {
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  if [ -z "$TOKEN" ] || [ "$TOKEN" = "null" ]; then
    echo "Error: Missing device access token. Managed Zero Trust devices do not expose a device token for /reg operations." >&2
    echo "Hint: Change the device name in Zero Trust Dashboard > Team & Resources > Devices." >&2
    return 1
  fi

  req --request PATCH "$CF_API_BASE/reg/${ID}" \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}" \
    --data '{"name":"'$DEVICE_NAME'"}' |
    json_pretty
}

# Change license
change_license() {
  [ "$#" = 3 ] && ID="$1" && TOKEN="$2" && LICENSE="$3"
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  req --request PUT "$CF_API_BASE/reg/${ID}/account" \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}" \
    --data '{"license": "'$LICENSE'"}' |
    json_pretty
}

# Unbind device
unbind_devide() {
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  req --request PATCH "$CF_API_BASE/reg/${ID}" \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}" \
    --data '{"active":false}' |
    json_pretty
}

# Cancel account
cancle_account() {
  [ "$#" = 2 ] && ID="$1" && TOKEN="$2"
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information

  RESULT=$(req --request DELETE "$CF_API_BASE/reg/${ID}" \
    --head \
    --silent \
    --location \
    --header "User-Agent: $CF_USER_AGENT" \
    --header "CF-Client-Version: $CF_CLIENT_VERSION" \
    --header 'Content-Type: application/json' \
    --header "Authorization: Bearer ${TOKEN}" | awk '/HTTP/{print $(NF-1)}')

  grep -qw '204' <<<"$RESULT" && echo " Success. The account has been cancelled. " || echo " Failure. The account is not available. "
}

# Decode reserved
decode_reserved() {
  [[ -z "$ID" && -z "$TOKEN" ]] && fetch_account_information
  [ -z "$CLIENT_ID" ] && {
    fetch_client_id=$(device_information)
    CLIENT_ID=$(expr " $fetch_client_id" | awk -F'"' '/client_id/{print $4}')
  }
  RESERVED=$(compute_reserved "$CLIENT_ID")

  echo -e "client id: $CLIENT_ID\nreserved : $RESERVED"
}

# Get Team token
get_token() {
  until grep -sq 'HTTP/2 302' <<<"$DATA_1"; do
    ((ERROR_ORGANIZATION_TIME++))
    if [ "$ERROR_ORGANIZATION_TIME" = 1 ]; then
      [ -z "$ORGANIZATION" ] && read -rp "Organization: " ORGANIZATION
      [ -z "$EMAIL" ] && read -rp "Email: " EMAIL
    elif [[ "$ERROR_ORGANIZATION_TIME" > 5 ]]; then
      echo " Error: Please check your organization name! " && exit 1
    else
      read -rp "Please re-enter the organization: " ORGANIZATION
    fi
    DATA_1=$(req -I -s "https://${ORGANIZATION}.cloudflareaccess.com/warp" | grep -E '^HTTP/2|^location|CF_AppSession=' | sed 's/\r//g')
  done

  KID=$(echo "$DATA_1" | sed -n '/^location/ s/.*?kid=//p')

  CF_APPSESSION=$(echo "$DATA_1" | awk -F '[=;]' '/CF_AppSession=/{print $2}')

  CF_SESSION=$(req "https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/login/${ORGANIZATION}.cloudflareaccess.com?kid=${KID}" \
    --head \
    --silent \
    -H "cookie: CF_AppSession=$CF_APPSESSION" \
    -H 'user-agent: okhttp/3.12.1' |
    awk -F '[=;]' '/CF_Session=/{print $2}' | sed 's/\r//g')

  NONCE=$(req "https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/verify-code/${ORGANIZATION}.cloudflareaccess.com?kid=${KID}" \
    --include \
    --silent \
    -H 'content-type: application/x-www-form-urlencoded' \
    -H "cookie: CF_AppSession=$CF_APPSESSION; CF_Session=$CF_SESSION" \
    -H "origin: https://${ORGANIZATION}.cloudflareaccess.com" \
    -H "referer: https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/login/${ORGANIZATION}.cloudflareaccess.com?kid=${KID}" \
    -H 'user-agent: okhttp/3.12.1' \
    --data-raw "email=${EMAIL}&client_id=&connector_id=&connector_type=&redirect_url=" |
    sed -n '/^location/ s/^location.*&nonce=//p' | sed 's/\r//g')

  until [ "$(grep -cs '^set-cookie:' <<<"$DATA_2")" = '2' ]; do
    ((ERROR_CODE_TIME++))
    if [ "$ERROR_CODE_TIME" = 1 ]; then
      read -rp "Enter the verification code and press [r] to resend the email: " CODE
    elif [[ "$ERROR_CODE_TIME" > 5 ]]; then
      echo " Failed too many times and the script exits. " && exit 1
    else
      read -rp "Please re-enter the verification code and press [r] to resend the email: " CODE
    fi
    if [[ "$CODE" =~ ^[0-9]{6}$ ]]; then
      DATA_2=$(req "https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/callback" \
        --include \
        --silent \
        -H 'content-type: application/x-www-form-urlencoded' \
        -H "cookie: CF_AppSession=$CF_APPSESSION; CF_Session=$CF_SESSION" \
        -H "origin: https://${ORGANIZATION}.cloudflareaccess.com" \
        -H "referer: https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/verify-code/${ORGANIZATION}.cloudflareaccess.com?kid=${KID}&nonce=${NONCE}" \
        -H 'user-agent: okhttp/3.12.1' \
        --data-raw "code=${CODE}&nonce=${NONCE}" | grep -E '^location.*authorized|CF_Authorization=|CF_Device=' | sed 's/\r//g')
    elif [[ "$CODE" =~ ^[Rr] ]]; then
      unset CODE DATA_2
      req "https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/resend-code?nonce=${NONCE}" \
        --include \
        --silent \
        -H "cookie: CF_AppSession=$CF_APPSESSION; CF_Session=$CF_SESSION" \
        -H "referer: https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/verify-code/${ORGANIZATION}.cloudflareaccess.com?kid=${KID}&nonce=${NONCE}" \
        -H 'user-agent: okhttp/3.12.1' >/dev/null 2>&1
    fi
  done

  CF_AUTHORIZATION=$(echo "$DATA_2" | awk -F '[=;]' '/CF_Authorization=/{print $2}')
  CF_DEVICE=$(echo "$DATA_2" | awk -F '[=;]' '/CF_Device=/{print $2}')

  TEAM_TOKEN=$(req -i -s "https://${ORGANIZATION}.cloudflareaccess.com/warp" \
    -H "cookie: CF_AppSession=${CF_APPSESSION}; CF_Authorization=${CF_AUTHORIZATION}; CF_Device=${CF_DEVICE}" \
    -H "referer: https://${ORGANIZATION}.cloudflareaccess.com/cdn-cgi/access/verify-code/${ORGANIZATION}.cloudflareaccess.com?kid=${KID}" \
    -H 'user-agent: okhttp/3.12.1' |
    awk -F \' '/location.href/{print $2}' | grep -o "com\.cloudflare\.warp.*")

  if grep -q "^com\.cloudflare\.warp" <<<"$TEAM_TOKEN"; then
    grep -q 'is_output' <<<"$1" && echo "$TEAM_TOKEN" && exit 0
  else
    echo -e " Failed to get team token. \n" && exit 1
  fi
}

[[ "$#" -eq '0' ]] && help && exit

# MASQUE default parameters
CONFIG_FILE="config.json"
DEVICE_NAME=""
NAME_OPTION=false
REGEN_KEY=false
ACTION=""
RUN=""

while [[ $# -ge 1 ]]; do
  case "${1,,}" in
  -f | --file)
    shift
    REGISTER_PATH="$1"
    CONFIG_FILE="$1"
    shift
    ;;
  -r | --register)
    RUN=register_account
    shift
    ;;
  -d | --device)
    RUN=device_information
    shift
    ;;
  -a | --app)
    RUN=app_information
    shift
    ;;
  -b | --bind)
    RUN=account_binding_devices
    shift
    ;;
  -n | --name)
    shift
    DEVICE_NAME="$1"
    NAME_OPTION=true
    shift
    ;;
  -l | --license)
    shift
    LICENSE="$1"
    RUN=change_license
    shift
    ;;
  -u | --unbind)
    RUN=unbind_devide
    shift
    ;;
  -c | --cancle)
    RUN=cancle_account
    shift
    ;;
  -i | --id)
    RUN=decode_reserved
    shift
    ;;
  -t | --token)
    shift
    TEAM_TOKEN=$(sed 's/.*?token=//' <<<"$1")
    shift
    ;;
  -e | --email)
    RUN=register_account
    shift
    EMAIL="$1"
    shift
    ;;
  -o | --organization)
    RUN=register_account
    shift
    ORGANIZATION="$1"
    shift
    ;;
  -m | --masque-register)
    RUN=masque_register_account
    ACTION="register"
    shift
    ;;
  -s | --masque-enroll)
    RUN=masque_enroll_account
    ACTION="enroll"
    shift
    ;;
  -p | --device-name)
    shift
    DEVICE_NAME="$1"
    shift
    ;;
  -k | --regen-key)
    REGEN_KEY=true
    shift
    ;;
  -h | --help)
    help
    exit
    ;;
  *)
    help
    exit
    ;;
  esac
done

# Parameter validation
# A standalone --name keeps the original "change device name" behavior.
# When combined with --register/--masque-register/--masque-enroll, the name is
# applied during that operation instead.
if [ "$NAME_OPTION" = true ] && [ -z "$RUN" ]; then
  RUN=change_device_name
fi

if grep -q . <<<"$EMAIL" || grep -q . <<<"$ORGANIZATION"; then
  if grep -q . <<<"$REGISTER_PATH"; then
    RUN="register_account"
    get_token no_output
  else
    RUN="get_token is_output"
  fi
fi

# Execute based on parameters
if [ -z "$RUN" ]; then
  help
  exit 1
fi
$RUN
