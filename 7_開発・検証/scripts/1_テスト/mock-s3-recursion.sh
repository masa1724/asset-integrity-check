#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${TEST_EXPECTED_AWS_PROFILE:-} ]]; then
    [[ ${AWS_PROFILE:-} == "$TEST_EXPECTED_AWS_PROFILE" ]] || { printf 'Standard AWS profile environment was lost\n' >&2; exit 2; }
fi
if [[ $1 == s3 ]]; then
    [[ $2 == cp && $5 == --recursive ]]
    uri=${3#s3://}; prefix=${uri#*/}; output=$4
    [[ $prefix != special/ && $prefix != empty/ ]]
    shift 5
    depth=recursive
    while (($#)); do
        case $1 in
            --only-show-errors) shift ;;
            --exclude) if [[ $2 == '*/*' ]]; then depth=shallow; fi; shift 2 ;;
            *) exit 2 ;;
        esac
    done
    printf 'cp|%s|%s|\n' "$prefix" "$depth" >> "$TEST_AWS_TRACE"
    for relative in root.txt .hidden.env dir/deep.txt dir/nested/value.conf virtual/deep.txt; do
        if [[ $depth == shallow && $relative == */* ]]; then continue; fi
        mkdir -p -- "$(dirname -- "$output/$relative")"
        cp -- "$TEST_S3_ROOT/$relative" "$output/$relative"
        printf 'downloaded|%s|%s|%s\n' "$prefix" "$depth" "$relative" >> "$TEST_AWS_TRACE"
    done
    exit
fi
[[ $1 == s3api ]] || exit 2
shift; operation=$1; shift
prefix=''; delimiter=''; key=''; query=''; output=''
while (($#)); do
    case $1 in
        --prefix) prefix=$2; shift 2;;
        --delimiter) delimiter=$2; shift 2;;
        --key) key=$2; shift 2;;
        --query) query=$2; shift 2;;
        --bucket|--output|--if-match) shift 2;;
        *) output=$1; shift;;
    esac
done
printf '%s|%s|%s|%s\n' "$operation" "$prefix" "$delimiter" "$key" >> "$TEST_AWS_TRACE"
if [[ $operation == list-objects-v2 ]]; then
    if [[ $query == length* ]]; then printf '0\n'; exit; fi
    if [[ $prefix == empty/ ]]; then printf 'None\n'; exit; fi
    if [[ $prefix == special/ ]]; then
        printf 'special/same\t"file"\t1\t2026-12-01T07:08:09Z\nspecial/same/child.txt\t"file"\t1\t2026-12-01T07:08:09Z\n'
        exit
    fi
    if [[ $query == CommonPrefixes* ]]; then printf '%sdir/\n%svirtual/\n' "$prefix" "$prefix"; exit; fi
    for relative in '' root.txt .hidden.env dir/ dir/nested/ dir/deep.txt dir/nested/value.conf virtual/deep.txt; do
        if [[ $delimiter == / && $relative == */* ]]; then continue; fi
        if [[ -z $relative || $relative == */ ]]; then
            printf '%s%s\t"marker"\t0\t2026-12-01T10:01:02Z\n' "$prefix" "$relative"
        else
            etag='"file"'
            if [[ ${TEST_S3_LIST_CHANGED:-0} == 1 && $prefix == release/static/ && $relative == root.txt ]] &&
                grep -q '^cp|release/static/|' "$TEST_AWS_TRACE"; then etag='"changed"'; fi
            printf '%s%s\t%s\t%s\t2026-12-01T07:08:09Z\n' "$prefix" "$relative" "$etag" "$(stat -c %s -- "$TEST_S3_ROOT/$relative")"
        fi
    done
elif [[ $operation == head-object ]]; then
    if [[ ${TEST_HEAD_ERROR:-} == 403 ]]; then
        printf 'An error occurred (403) when calling the HeadObject operation: Forbidden\n' >&2; exit 255
    fi
    if [[ $key == */virtual/ ]]; then
        printf 'An error occurred (404) when calling the HeadObject operation: Not Found\n' >&2; exit 254
    fi
    [[ $key == */dir/ ]]
    printf '"marker"\t0\t2026-12-02T10:01:02Z\n'
else
    [[ $operation == get-object ]]
    case $key in
        special/same) printf a > "$output" ;;
        special/same/child.txt) printf b > "$output" ;;
        *) exit 2 ;;
    esac
fi
