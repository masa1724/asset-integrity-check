#!/usr/bin/env bash

printf 'Glueのジョブ名を取得しています。\n' >&2
if ! bash --noprofile --norc -o pipefail scripts/common/glue-job-names.sh > "$work/glue-job-names"; then
    printf 'MC_ERROR: Collect_Glue.JobNamesCommand の実行に失敗しました。\n' >&2
    exit 2
fi

sort -u -- "$work/glue-job-names" > "$work/glue-job-names.sorted"
glue_count=0
while IFS= read -r job; do
    [[ -n $job ]] || continue
    printf 'Glueのジョブ定義を取得しています: %s\n' "$job" >&2
    if ! aws glue get-job --job-name="$job" --output json > "$work/glue-job.json" || [[ ! -s $work/glue-job.json ]]; then
        printf '警告: Glueのジョブ定義を取得できませんでした: %s\n' "$job" >&2
        printf '%s' '{"DefinitionUnavailable":true}' > "$work/glue-job.json"
    fi
    job_key=$(hexkey "$job")
    job_hash=$(hashfile "$work/glue-job.json")
    printf 'G|%s|%s\n' "$job_key" "$job_hash" >> "$work/records"
    bodyfile G "$job_key" "$job_hash" "$work/glue-job.json"
    glue_count=$((glue_count+1))
done < "$work/glue-job-names.sorted"

if (( glue_count == 0 )); then
    printf '警告: Glueの収集対象ジョブが0件です。\n' >&2
fi
