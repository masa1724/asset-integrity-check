#!/usr/bin/env bash

printf 'Glueのジョブ名を取得しています。\n' >&2
if ! bash --noprofile --norc -o pipefail scripts/common/glue-job-names.sh > "$work/glue-job-names"; then
    printf 'MC_ERROR: Collect_Glue.JobNamesCommand の実行に失敗しました。\n' >&2
    exit 2
fi

sort -u -- "$work/glue-job-names" > "$work/glue-job-names.sorted"
declare -A glue_job_by_key=()
: > "$work/glue-jobs"
while IFS= read -r line; do
    line=${line%$'\r'}
    [[ -n $line ]] || continue
    job=${line%%,*}
    comparison_name=$job
    if [[ $line == *,* ]]; then comparison_name=${line#*,}; fi
    if [[ ! $job =~ [^[:space:]] || ! $comparison_name =~ [^[:space:]] || $comparison_name == *,* || $line =~ [[:cntrl:]] ]]; then
        printf 'MC_ERROR: Collect_Glue.JobNamesCommand は1行に実ジョブ名、または実ジョブ名,比較用名称を出力してください。\n' >&2
        exit 2
    fi
    job_key=$(hexkey "$comparison_name")
    if [[ -n ${glue_job_by_key[$job_key]-} ]]; then
        if [[ ${glue_job_by_key[$job_key]} == "$job" ]]; then continue; fi
        printf 'MC_ERROR: Glueの比較用名称が重複しています: %s（%s / %s）\n' \
            "$comparison_name" "${glue_job_by_key[$job_key]}" "$job" >&2
        exit 2
    fi
    glue_job_by_key[$job_key]=$job
    printf '%s\t%s\t%s\n' "$job_key" "$job" "$comparison_name" >> "$work/glue-jobs"
done < "$work/glue-job-names.sorted"

glue_count=0
while IFS=$'\t' read -r job_key job comparison_name; do
    printf 'Glueのジョブ定義を取得しています: %s\n' "$job" >&2
    if ! aws glue get-job --job-name="$job" --output json > "$work/glue-job.json" || [[ ! -s $work/glue-job.json ]]; then
        printf '警告: Glueのジョブ定義を取得できませんでした: %s\n' "$job" >&2
        printf '%s' '{"DefinitionUnavailable":true}' > "$work/glue-job.json"
    fi
    job_hash=$(hashfile "$work/glue-job.json")
    printf 'G|%s|%s\n' "$job_key" "$job_hash" >> "$work/records"
    if [[ $job != "$comparison_name" ]]; then
        printf 'N|G|%s|%s\n' "$job_key" "$(hexkey "$job")" >> "$work/records"
    fi
    bodyfile G "$job_key" "$job_hash" "$work/glue-job.json"
    glue_count=$((glue_count+1))
done < "$work/glue-jobs"

if (( glue_count == 0 )); then
    printf '警告: Glueの収集対象ジョブが0件です。\n' >&2
fi
