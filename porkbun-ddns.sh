#!/usr/bin/env bash
#
# Project:     Porkbun DDNS CLI
# Author:      Mr.Chu
# Requirement: bash, curl, dig (jq optional)
#
# Reference: https://porkbun.com/api/json/v3/documentation
#
set -uo pipefail

URI_ENDPOINT="https://api.porkbun.com/api/json/v3/dns/editByNameType"
PROJECT="Porkbun DDNS CLI v1.2.0 (2026.12.8)"
COPYRIGHT="Copyright (c) 2023-2026 Mr.Chu"
LICENSE="MIT License: <https://opensource.org/licenses/MIT>"

API_KEY=""
SECRET_KEY=""
DOMAIN=""
STATE_DIR=""
STATE_FILE=""
LOCK_DIR=""
QUIET=0
FORCE=0
IP_ADDR_V4="NULL"
IP_ADDR_V6="NULL"

HOSTS=()
CMD_HOSTS=()
TYPES_RAW=""
TYPES=()
declare -A CACHE=()

RE_V4='^(25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})(\.(25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})){3}$'
RE_V6='^([0-9a-fA-F]{0,4}:){1,7}[0-9a-fA-F]{0,4}$'
RE_HOST='^([a-zA-Z0-9-]{1,63}\.)+[a-zA-Z0-9-]{1,63}$'
RE_LABEL='^[a-zA-Z0-9-]{1,63}$'
RE_KEY='^[0-9a-z_]{68}$'

HELP="Usage: porkbun-ddns.sh [options]

Options:
  --help, -h                     Show this help message.
  --version, -V                  Show version info.
  --api-key, -ak <apikey>        Porkbun API Key.
  --secret-key, -sk <secretkey>  Porkbun Secret Key.
  --domain, -d <domain>          Root domain, e.g. example.com.
  --host, -H <host>              Hostname to update; use @ for root.
  --types <types>                Record types to manage: A,AAAA (default).
  --config-file, -c <file>       Read options from a config file.
  --state-dir <dir>              Directory for lastIPs/lock.
  --state-file <file>            State file path.
  --force, -f                    Update even if cached IP is unchanged.
  --quiet, -q                    Suppress success output.

Config file keys:
  apikey, secretkey, domain, hosts, types, state_file

Examples:
  porkbun-ddns.sh -c /etc/porkbun.conf
  porkbun-ddns.sh -ak \"\$API_KEY\" -sk \"\$SECRET_KEY\" -d example.com -H home -H @
  porkbun-ddns.sh -c /etc/porkbun.conf --types AAAA

Exit codes:
  0  All configured records are up to date.
  1  At least one update failed.
  9  Arguments or configuration error.
"

show_help() {
    printf '%s\n\n%s\n' "$PROJECT" "$HELP"
    exit 0
}

show_version() {
    printf '%s\n%s\n%s\n' "$PROJECT" "$COPYRIGHT" "$LICENSE"
    exit 0
}

log() {
    [ "$QUIET" -eq 1 ] && return 0
    printf '%s %s\n' "$(date '+%F %T')" "$*"
}

err() {
    printf '%s ERROR: %s\n' "$(date '+%F %T')" "$*" >&2
}

trim() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

need_arg() {
    if [ "$#" -lt 2 ]; then
        err "Missing value for $1"
        exit 9
    fi
}

check_key() {
    local key="$1" name="$2"
    if [[ ! "$key" =~ $RE_KEY ]]; then
        err "Invalid $name format"
        exit 9
    fi
}

check_domain() {
    if [[ ! "$1" =~ $RE_HOST ]]; then
        err "Invalid domain format: $1"
        exit 9
    fi
}

check_host() {
    local host="$1"
    if [ "$host" = "@" ]; then
        if [ -z "$DOMAIN" ]; then
            err "@ requires --domain or domain= in the config file"
            exit 9
        fi
        return 0
    fi
    if [[ ! "$host" =~ $RE_HOST ]]; then
        if [ -n "$DOMAIN" ] && [[ "$host" =~ $RE_LABEL ]]; then
            return 0
        fi
        err "Invalid host format: $host"
        exit 9
    fi
}

parse_types() {
    local item
    local -a items=()

    TYPES=()
    if [ -z "$TYPES_RAW" ]; then
        TYPES=(A AAAA)
        return 0
    fi

    IFS=',' read -r -a items <<< "$TYPES_RAW"
    for item in "${items[@]}"; do
        item="$(trim "$item")"
        item="${item^^}"
        [ -z "$item" ] && continue
        case "$item" in
            A|AAAA) ;;
            *)
                err "Invalid record type: $item"
                exit 9
                ;;
        esac
        case " ${TYPES[*]} " in
            *" $item "*) continue ;;
        esac
        TYPES+=("$item")
    done

    if [ "${#TYPES[@]}" -eq 0 ]; then
        err "No record type configured"
        exit 9
    fi
}

read_config_file() {
    local file="$1" line key value
    if [ ! -f "$file" ]; then
        err "Config file not found: $file"
        exit 9
    fi

    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        line="$(trim "$line")"
        [ -z "$line" ] && continue
        [[ "$line" == *=* ]] || continue

        key="$(trim "${line%%=*}")"
        value="$(trim "${line#*=}")"

        case "$key" in
            apikey)
                [ -z "$API_KEY" ] && API_KEY="$value"
                ;;
            secretkey)
                [ -z "$SECRET_KEY" ] && SECRET_KEY="$value"
                ;;
            domain)
                [ -z "$DOMAIN" ] && DOMAIN="$value"
                ;;
            hosts)
                local item
                local -a items=()
                IFS=',' read -r -a items <<< "$value"
                for item in "${items[@]}"; do
                    item="$(trim "$item")"
                    [ -n "$item" ] && HOSTS+=("$item")
                done
                ;;
            types)
                [ -z "$TYPES_RAW" ] && TYPES_RAW="$value"
                ;;
            state_file)
                [ -z "$STATE_FILE" ] && STATE_FILE="$value"
                ;;
        esac
    done < "$file"
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --help|-h)
                show_help
                ;;
            --version|-V)
                show_version
                ;;
            --api-key|-ak)
                need_arg "$@"
                check_key "$2" "API Key"
                API_KEY="$2"
                shift 2
                ;;
            --secret-key|-sk)
                need_arg "$@"
                check_key "$2" "Secret Key"
                SECRET_KEY="$2"
                shift 2
                ;;
            --domain|-d)
                need_arg "$@"
                DOMAIN="$2"
                shift 2
                ;;
            --host|-H)
                need_arg "$@"
                CMD_HOSTS+=("$2")
                shift 2
                ;;
            --types)
                need_arg "$@"
                TYPES_RAW="$2"
                shift 2
                ;;
            --config-file|-c)
                need_arg "$@"
                read_config_file "$2"
                shift 2
                ;;
            --state-dir)
                need_arg "$@"
                STATE_DIR="$2"
                shift 2
                ;;
            --state-file)
                need_arg "$@"
                STATE_FILE="$2"
                shift 2
                ;;
            --force|-f)
                FORCE=1
                shift
                ;;
            --quiet|-q)
                QUIET=1
                shift
                ;;
            *)
                err "Unknown option: $1"
                exit 9
                ;;
        esac
    done

    # Command-line hosts take precedence over the config file.
    if [ "${#CMD_HOSTS[@]}" -gt 0 ]; then
        HOSTS=("${CMD_HOSTS[@]}")
    fi

    if [ -n "$DOMAIN" ]; then
        check_domain "$DOMAIN"
    fi

    if [ -z "$API_KEY" ]; then
        err "No valid API Key"
        exit 9
    fi
    check_key "$API_KEY" "API Key"

    if [ -z "$SECRET_KEY" ]; then
        err "No valid Secret Key"
        exit 9
    fi
    check_key "$SECRET_KEY" "Secret Key"

    if [ "${#HOSTS[@]}" -eq 0 ]; then
        err "No host configured"
        exit 9
    fi

    local host
    for host in "${HOSTS[@]}"; do
        check_host "$host"
    done

    local cmd
    for cmd in curl dig; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            err "Required command not found: $cmd"
            exit 9
        fi
    done

    parse_types
}

init_state() {
    local default_dir

    if [ -n "$STATE_FILE" ]; then
        STATE_DIR="$(dirname "$STATE_FILE")"
    else
        if [ -z "$STATE_DIR" ]; then
            if [ -n "${XDG_STATE_HOME:-}" ]; then
                default_dir="$XDG_STATE_HOME/porkbun-ddns"
            elif [ "$(id -u)" -eq 0 ]; then
                default_dir="/var/lib/porkbun-ddns"
            else
                default_dir="${HOME:-/tmp}/.local/state/porkbun-ddns"
            fi
            STATE_DIR="$default_dir"
        fi
        STATE_FILE="$STATE_DIR/lastIPs"
    fi

    if ! mkdir -p "$STATE_DIR"; then
        err "Cannot create state directory: $STATE_DIR"
        exit 1
    fi
}

acquire_lock() {
    local lock_file="$STATE_DIR/lock"

    exec 9>"$lock_file" || {
        err "Cannot open lock file: $lock_file"
        exit 1
    }

    if command -v flock >/dev/null 2>&1; then
        if ! flock -n 9; then
            err "Another instance is already running"
            exit 0
        fi
    else
        LOCK_DIR="$STATE_DIR/lock.d"
        if ! mkdir "$LOCK_DIR" 2>/dev/null; then
            err "Another instance is already running"
            exit 0
        fi
        trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT
    fi
}

load_cache() {
    local host type ip
    CACHE=()
    [ -f "$STATE_FILE" ] || return 0

    while read -r host type ip; do
        [ -n "$host" ] || continue
        [ -n "$type" ] || continue
        [ -n "$ip" ] || continue
        CACHE["$host|$type"]="$ip"
    done < "$STATE_FILE"
}

save_cache() {
    local host type key tmp
    local -a lines=()

    for host in "${HOSTS[@]}"; do
        split_host "$host" || continue
        for type in "${TYPES[@]}"; do
            key="$HOST_FQDN|$type"
            [ -n "${CACHE[$key]:-}" ] || continue
            lines+=("$HOST_FQDN $type ${CACHE[$key]}")
        done
    done

    tmp="${STATE_FILE}.tmp.$$"
    if [ "${#lines[@]}" -eq 0 ]; then
        rm -f "$STATE_FILE" "$tmp"
        return 0
    fi
    if ! printf '%s\n' "${lines[@]}" > "$tmp"; then
        rm -f "$tmp"
        err "Cannot write state file: $STATE_FILE"
        return 1
    fi
    if [ -f "$STATE_FILE" ] && cmp -s "$tmp" "$STATE_FILE"; then
        rm -f "$tmp"
        return 0
    fi
    chmod 600 "$tmp" 2>/dev/null || true
    if ! mv -f "$tmp" "$STATE_FILE"; then
        rm -f "$tmp"
        err "Cannot replace state file: $STATE_FILE"
        return 1
    fi
    return 0
}

split_host() {
    local host="$1" labels

    SUBDOMAIN=""
    DOMAIN_NAME=""
    HOST_FQDN=""

    if [ -n "$DOMAIN" ]; then
        DOMAIN_NAME="$DOMAIN"
        if [ "$host" = "@" ] || [ "$host" = "$DOMAIN" ]; then
            HOST_FQDN="$DOMAIN"
        elif [[ "$host" == *."$DOMAIN" ]]; then
            SUBDOMAIN="${host%."$DOMAIN"}"
            HOST_FQDN="$host"
        elif [[ "$host" != *.* ]]; then
            SUBDOMAIN="$host"
            HOST_FQDN="$host.$DOMAIN"
        else
            err "Host '$host' is not inside domain '$DOMAIN'"
            return 1
        fi
    else
        if [ "$host" = "@" ]; then
            err "@ requires --domain or domain= in the config file"
            return 1
        fi
        labels="$(awk -F. '{print NF}' <<< "$host")"
        if [ "$labels" -lt 2 ]; then
            err "Invalid host format: $host"
            return 1
        fi
        DOMAIN_NAME="$(awk -F. '{print $(NF-1)"."$NF}' <<< "$host")"
        if [ "$labels" -eq 2 ]; then
            SUBDOMAIN=""
            HOST_FQDN="$host"
        else
            SUBDOMAIN="${host%.$DOMAIN_NAME}"
            HOST_FQDN="$host"
        fi
    fi
    return 0
}

get_curr_ip() {
    local family="$1" arg result regex candidate index rand

    if [ "$family" = "-4" ]; then
        arg="-4"
        regex="$RE_V4"
        local -a candidates=(
            "dig @one.one.one.one whoami.cloudflare TXT ch -4 +short 2>/dev/null | tr -d '\"' | head -n1"
            "dig @ns1.google.com o-o.myaddr.l.google.com TXT -4 +short 2>/dev/null | tr -d '\"' | head -n1"
            "dig @resolver1.opendns.com myip.opendns.com A -4 +short 2>/dev/null | head -n1"
        )
    elif [ "$family" = "-6" ]; then
        arg="-6"
        regex="$RE_V6"
        local -a candidates=(
            "dig @one.one.one.one whoami.cloudflare TXT ch -6 +short 2>/dev/null | tr -d '\"' | head -n1"
            "dig @ns1.google.com o-o.myaddr.l.google.com TXT -6 +short 2>/dev/null | tr -d '\"' | head -n1"
            "dig @resolver1.ipv6-sandbox.opendns.com myip.opendns.com AAAA -6 +short 2>/dev/null | head -n1"
        )
    else
        return 1
    fi

    # Try the providers in random order.
    for ((index = ${#candidates[@]} - 1; index >= 0; index--)); do
        rand=$((RANDOM % (index + 1)))
        candidate="${candidates[index]}"
        candidates[index]="${candidates[rand]}"
        candidates[rand]="$candidate"
    done

    for candidate in "${candidates[@]}"; do
        result="$(eval "$candidate" 2>/dev/null || true)"
        result="$(printf '%s' "$result" | tr -d '"[:space:]')"
        if [[ "$result" =~ $regex ]]; then
            if [ "$arg" = "-4" ]; then
                IP_ADDR_V4="$result"
            else
                IP_ADDR_V6="$result"
            fi
            return 0
        fi
    done
    return 1
}

json_status() {
    local body="$1" status
    if command -v jq >/dev/null 2>&1; then
        status="$(printf '%s' "$body" | jq -r '.status // empty' 2>/dev/null || true)"
    else
        status="$(printf '%s' "$body" | sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
    fi
    printf '%s' "$status"
}

update_record() {
    local host="$1" type="$2" ip="$3" domain="$4" subdomain="$5"
    local url="$URI_ENDPOINT/$domain/$type"
    local json body status attempt max_attempts=3

    [ -n "$subdomain" ] && url="$url/$subdomain"

    json="$(printf '{"secretapikey":"%s","apikey":"%s","content":"%s"}' "$SECRET_KEY" "$API_KEY" "$ip")"

    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        if body="$(printf '%s' "$json" | curl \
            --silent --show-error --fail \
            --connect-timeout 10 --max-time 30 \
            --header 'Content-Type: application/json' \
            --data-binary @- "$url" 2>&1)"; then
            status="$(json_status "$body")"
            if [ "$status" = "SUCCESS" ]; then
                return 0
            fi
            err "Porkbun rejected $host $type (attempt $attempt, status=${status:-unknown})"
        else
            err "Porkbun request failed for $host $type (attempt $attempt)"
        fi

        if [ "$attempt" -lt "$max_attempts" ]; then
            sleep $((attempt * 2))
        fi
    done
    return 1
}

update_records() {
    local host type key ip failed=0
    local -A seen=()

    for host in "${HOSTS[@]}"; do
        if ! split_host "$host"; then
            failed=1
            continue
        fi

        for type in "${TYPES[@]}"; do
            case "$type" in
                A) ip="$IP_ADDR_V4" ;;
                AAAA) ip="$IP_ADDR_V6" ;;
            esac

            [ "$ip" = "NULL" ] && continue
            key="$HOST_FQDN|$type"
            seen["$key"]=1

            if [ "$FORCE" -eq 0 ] && [ "${CACHE[$key]:-}" = "$ip" ]; then
                log "$HOST_FQDN $type unchanged ($ip)"
                continue
            fi

            if update_record "$HOST_FQDN" "$type" "$ip" "$DOMAIN_NAME" "$SUBDOMAIN"; then
                CACHE["$key"]="$ip"
                log "$HOST_FQDN $type updated to $ip"
            else
                # Remove the cached value so the next run retries it.
                unset "CACHE[$key]"
                failed=1
            fi
        done
    done

    # Drop state entries for hosts/types no longer configured.
    for key in "${!CACHE[@]}"; do
        [ -n "${seen[$key]:-}" ] || unset "CACHE[$key]"
    done

    save_cache || failed=1
    return "$failed"
}

main() {
    local need4=0 need6=0 type

    init_state
    acquire_lock

    for type in "${TYPES[@]}"; do
        case "$type" in
            A) need4=1 ;;
            AAAA) need6=1 ;;
        esac
    done

    if [ "$need4" -eq 1 ] && ! get_curr_ip -4; then
        err "Unable to determine public IPv4 address"
    fi
    if [ "$need6" -eq 1 ] && ! get_curr_ip -6; then
        err "Unable to determine public IPv6 address"
    fi

    if [ "$IP_ADDR_V4" = "NULL" ] && [ "$IP_ADDR_V6" = "NULL" ]; then
        err "No usable public IP address found"
        exit 1
    fi

    load_cache
    update_records
    exit $?
}

parse_args "$@"
main
