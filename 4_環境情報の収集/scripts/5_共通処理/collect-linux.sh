#!/usr/bin/env bash
# Bash 4+, GNU coreutils/findutils, iconv, sqlcmd and AWS CLI. No Python or jq.
set -Eeuo pipefail
export LC_ALL=C
export AWS_PAGER=''
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
trap 'printf "MC_ERROR: Linux収集に失敗しました（%s 行目）。\n" "$LINENO" >&2' ERR
for tool in sha256sum iconv od tr find sort cmp stat mktemp sed grep cut date cp chmod mv tar gzip; do
    command -v "$tool" >/dev/null || { printf 'MC_ERROR: 必要なコマンドが見つかりません: %s\n' "$tool"; exit 2; }
done
sha256sum --status -c checksums.txt
package_id=$(tr -d '\r\n' < package.id)
[[ $(sha256sum checksums.txt | cut -d' ' -f1) == "${package_id,,}" ]]
environment=${1:?環境IDを指定してください（例 IT1）}
[[ $environment =~ ^[A-Za-z][A-Za-z0-9_-]*$ && $environment != LOCAL ]]
source "./config/$environment.env"
[[ $ENV_NAME == "$environment" ]]
for extension in "${TEXT_EXTENSIONS[@]-}"; do
    [[ -z $extension || $extension =~ ^[a-z0-9][a-z0-9_-]*$ ]]
done
sqlcmd_bin=${COLLECT_SQLCMD_PATH:-}
if [[ -n $sqlcmd_bin ]]; then
    if [[ $sqlcmd_bin != /* || ! -f $sqlcmd_bin || ! -x $sqlcmd_bin ]]; then
        printf 'MC_ERROR: Collect_SqlcmdPath に収集先Linux上の実行可能なファイルを指定してください: %s\n' "$sqlcmd_bin" >&2
        exit 2
    fi
elif command -v sqlcmd >/dev/null 2>&1; then
    sqlcmd_bin=sqlcmd
else
    for sqlcmd_dir in /opt/mssql-tools18/bin /opt/mssql-tools/bin; do
        if [[ -f $sqlcmd_dir/sqlcmd && -x $sqlcmd_dir/sqlcmd ]]; then
            sqlcmd_bin=$sqlcmd_dir/sqlcmd
            break
        fi
    done
    if [[ -z $sqlcmd_bin ]]; then
        printf 'MC_ERROR: sqlcmd が見つかりません。Collect_SqlcmdPath に収集先Linux上の絶対パスを指定してください。\n' >&2
        exit 2
    fi
fi
scopes=${COLLECT_SCOPES:-ddl,data,files,s3}
if [[ ! $scopes =~ ^ddl,data(,files)?(,s3)?(,glue)?$ ]]; then
    printf 'MC_ERROR: 収集範囲が無効です。\n' >&2
    exit 2
fi
if [[ ,$scopes, == *,glue,* ]] && ! command -v aws >/dev/null; then
    printf 'MC_ERROR: Glue収集には収集先LinuxのAWS CLIが必要です。\n' >&2
    exit 2
fi
if [[ ,$scopes, == *,s3,* ]]; then
    for tool in aws awk rm wc; do
        command -v "$tool" >/dev/null || { printf 'MC_ERROR: 必要なコマンドが見つかりません: %s\n' "$tool"; exit 2; }
    done
fi
[[ ${ASSET_CHECK_RUN_ID:-} =~ ^[a-f0-9]{32}$ && -n ${ASSET_CHECK_RUN_ROOT:-} ]]
[[ -d $ASSET_CHECK_RUN_ROOT && ! -L $ASSET_CHECK_RUN_ROOT ]]
[[ $(cat "$ASSET_CHECK_RUN_ROOT/.session") == "$ASSET_CHECK_RUN_ID" ]]
work=$ASSET_CHECK_RUN_ROOT/work
mkdir -m 700 -- "$work"
mkdir -m 700 -- "$work/tmp"
export TMPDIR=$work/tmp
trap 'unset SQLCMDPASSWORD' EXIT
connection_options=()
if [[ -n $DB_USER ]]; then
    connection_options=(-U "$DB_USER")
    [[ -n $DB_PASSWORD ]]
    export SQLCMDPASSWORD=$DB_PASSWORD
else
    unset SQLCMDPASSWORD
    connection_options=(-E)
fi
case "${DB_TRUST_SERVER_CERTIFICATE-0}" in
    0) ;;
    1) connection_options+=(-C);;
    *) printf 'MC_ERROR: DB_TRUST_SERVER_CERTIFICATE の値が無効です。\n' >&2; exit 2;;
esac
unset SQLCMDINI
hexkey() { printf '%s' "$1" | iconv -f UTF-8 -t UTF-16LE | od -An -v -tx1 | tr -d ' \n' | tr 'a-f' 'A-F'; }
hashfile() { sha256sum < "$1" | cut -d' ' -f1 | tr 'a-f' 'A-F'; }
is_text() {
    local name=${1,,} extension
    for extension in "${TEXT_EXTENSIONS[@]-}"; do
        [[ -n $extension && $name == *."$extension" ]] && return 0
    done
    return 1
}
is_excluded() {
    local kind=$1 id=$2 relative=$3 entry
    local paths="${kind}_EXCLUDE_PATHS_${id}[@]" trees="${kind}_EXCLUDE_TREES_${id}[@]"
    for entry in "${!paths-}"; do [[ $id/$relative != "$entry" ]] || return 0; done
    for entry in "${!trees-}"; do
        [[ -z $entry || $relative != "$entry"* ]] || return 0
    done
    return 1
}
is_selected() {
    local kind=$1 id=$2 relative=$3 entry
    local include_flag="${kind}_HAS_INCLUDE_$id"
    local paths="${kind}_INCLUDE_PATHS_${id}[@]" trees="${kind}_INCLUDE_TREES_${id}[@]"
    if is_excluded "$kind" "$id" "$relative"; then return 1; fi
    [[ ${!include_flag-0} == 1 ]] || return 0
    for entry in "${!paths-}"; do [[ $id/$relative != "$entry" ]] || return 0; done
    for entry in "${!trees-}"; do
        [[ -z $entry || $relative != "$entry"* ]] || return 0
    done
    return 1
}
aliased_path() {
    local kind=$1 id=$2 relative=$3 pattern candidate='' destination='' index=0
    local patterns="${kind}_ALIAS_PATTERNS_${id}[@]" paths="${kind}_ALIAS_PATHS_${id}[@]"
    local -a destinations=("${!paths-}")
    for pattern in "${!patterns-}"; do
        if [[ -n $pattern && -n $relative && $relative != */ && $relative =~ $pattern ]]; then
            candidate=${destinations[index]}
            if [[ -n $destination && $destination != "$candidate" ]]; then
                printf 'PathAliases で %s/%s に複数の照合名が指定されています: %s、%s\n' "$id" "$relative" "$destination" "$candidate" >&2
                return 2
            fi
            destination=$candidate
        fi
        index=$((index+1))
    done
    printf '%s' "${destination:-$relative}"
}
is_archive() {
    local kind=$1 name=$2 selected
    if [[ $kind == FILE ]]; then
        for selected in "${ARCHIVE_FILE_PATHS[@]-}"; do [[ $selected != "$name" ]] || return 0; done
    else
        for selected in "${ARCHIVE_S3_PATHS[@]-}"; do [[ $selected != "$name" ]] || return 0; done
    fi
    return 1
}
bodyfile() {
    local kind=$1 keyhex=$2 hash=$3 source=$4 sequence=1 hex
    if [[ ! -s $source ]]; then printf 'B|%s|%s|%s|1|\n' "$kind" "$keyhex" "$hash" >> "$work/records"; return; fi
    od -An -v -tx1 -w1000 -- "$source" | while IFS= read -r hex; do
        hex=$(printf '%s' "$hex" | tr -d ' ' | tr 'a-f' 'A-F')
        printf 'B|%s|%s|%s|%s|%s\n' "$kind" "$keyhex" "$hash" "$sequence" "$hex" >> "$work/records"
        sequence=$((sequence+1))
    done
}
collect_sql() {
    local name=$1
    printf 'Collecting %s...\n' "$name" >&2
    # -h cannot be combined with -y 0. The hex key and body chunk from Emit-Snapshot.sql fit within 8000 characters.
    # Trim padded records before writing them to disk. SQL diagnostics and progress stay on stderr.
    if ! "$sqlcmd_bin" -S "$DB_SERVER" -d "$DB_NAME" "${connection_options[@]}" -b -r 1 -h -1 -y 8000 -w 65535 -x -f 65001 -l 30 -t 600 -i "scripts/common/$name.sql" |
        sed 's/^[[:space:]]*//;s/[[:space:]]*$//;/^$/d' > "$work/$name"; then
        local -a pipeline_status=("${PIPESTATUS[@]}")
        if (( pipeline_status[1] != 0 )); then
            printf 'MC_ERROR: %s のSQL出力を保存できませんでした（終了コード %s）。\n' "$name" "${pipeline_status[1]}" >&2
            exit "${pipeline_status[1]}"
        fi
        printf 'MC_ERROR: %s の収集中に sqlcmd が失敗しました（終了コード %s）。\n' "$name" "${pipeline_status[0]}" >&2
        exit "${pipeline_status[0]}"
    fi
    if grep -Ev '^([DMTLI]\|([0-9A-F]{4})+\|[0-9A-F]{64}|B\|[DMTLI]\|([0-9A-F]{4})+\|[0-9A-F]{64}\|[1-9][0-9]*\|([0-9A-F]{2})*)$' "$work/$name"; then
        printf 'MC_ERROR: SQL出力のレコード形式が無効です。\n' >&2; exit 2
    fi
    cat "$work/$name" >> "$work/records"
}
: > "$work/records"
collect_sql ddl
collect_sql data
unset SQLCMDPASSWORD
printf 'DML collection complete.\n' >&2

if [[ ,$scopes, == *,files,* ]]; then printf 'Collecting FILE...\n' >&2; fi
source scripts/linux/collect-files.sh
if [[ ,$scopes, == *,s3,* ]]; then printf 'Collecting S3...\n' >&2; fi
source scripts/linux/collect-s3.sh
if [[ ,$scopes, == *,glue,* ]]; then
    source scripts/linux/collect-glue.sh
fi

printf 'Packaging collection result...\n' >&2
plan_id=$(tr -d '\r\n' < plan.id)
[[ $plan_id =~ ^[0-9A-F]{64}$ ]]
collected_utc=$(date -u +%FT%TZ)
IFS=, read -r -a scope_names <<< "$scopes"
{
    # Environment, plan ID and scope names have been restricted to JSON-safe characters.
    printf '%s\n' '---' '{'
    printf '  "Environment": "%s",\n' "$environment"
    printf '  "PlanId": "%s",\n' "$plan_id"
    printf '  "Scopes": ["%s"' "${scope_names[0]}"
    printf ', "%s"' "${scope_names[@]:1}"
    printf '],\n'
    if [[ ,$scopes, == *,files,* ]]; then
        printf '  "FileDirectoriesCollected": true,\n'
    fi
    printf '  "TextExtensions": ['
    separator=''
    for extension in "${TEXT_EXTENSIONS[@]-}"; do
        [[ -n $extension ]] || continue
        printf '%s"%s"' "$separator" "$extension"
        separator=', '
    done
    printf '],\n'
    printf '  "CollectedUTC": "%s"\n' "$collected_utc"
    printf '%s\n' '}' '---' 'V|2'
    cat scripts/common/input.records
    cat "$work/records"
} > "$work/snapshot.txt"
tar --format=ustar -czf "$work/result.tar.gz" -C "$work" snapshot.txt
