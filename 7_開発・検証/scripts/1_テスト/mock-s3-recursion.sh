#!/usr/bin/env bash
set -euo pipefail
[[ $1 == s3api ]] || { printf 'Unexpected AWS CLI global option\n' >&2; exit 2; }
if [[ -n ${TEST_EXPECTED_AWS_PROFILE:-} ]]; then
    [[ ${AWS_PROFILE:-} == "$TEST_EXPECTED_AWS_PROFILE" ]] || { printf 'Standard AWS profile environment was lost\n' >&2; exit 2; }
fi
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
    if [[ $query == CommonPrefixes* ]]; then printf '%sdir/\n%svirtual/\n' "$prefix" "$prefix"; exit; fi
    for relative in '' root.txt .hidden.env dir/ dir/nested/ dir/deep.txt dir/nested/value.conf virtual/deep.txt; do
        if [[ $delimiter == / && $relative == */* ]]; then continue; fi
        if [[ -z $relative || $relative == */ ]]; then
            printf '%s%s\t"marker"\t0\t2026-12-01T10:01:02Z\n' "$prefix" "$relative"
        else
            printf '%s%s\t"file"\t%s\t2026-12-01T07:08:09Z\n' "$prefix" "$relative" "$(stat -c %s -- "$TEST_S3_ROOT/$relative")"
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
    if [[ $key == */ ]]; then : > "$output"
    else
        relative=${key#release/static/};relative=${relative#deep/}
        cp -- "$TEST_S3_ROOT/$relative" "$output"
    fi
fi
