list_file_entries() {
    local entry file relative
    find "${find_args[@]}" -printf '%y%p\0' | while IFS= read -r -d '' entry; do
        file=${entry:1}
        relative=${file#"${root%/}/"}
        if [[ ${entry:0:1} == d ]]; then relative+='/'; fi
        if ! is_excluded FILE "$id" "$relative"; then printf '%s\0' "$entry"; fi
    done | sort -z
}

copy_file_body() {
    local source=$1 destination="$work/asset"
    if [[ ! -e $destination ]]; then
        : > "$destination" || return
    fi
    chmod 777 -- "$destination" && cp -- "$source" "$destination"
}

record_file_permission_failure() {
    local action=$1 diagnostic=$2 relative=$3 keyhex=$4
    cat -- "$diagnostic" >&2
    if grep -Eq ': (Permission denied|Operation not permitted)$' -- "$diagnostic"; then
        printf '警告: FILEの%sに必要な権限がありません: %s\n' "$action" "$relative" >&2
        printf 'E|F|%s\n' "$keyhex" >> "$work/records"
    else
        printf 'MC_ERROR: FILEの%sに失敗しました: %s\n' "$action" "$relative" >&2
        exit 2
    fi
}

directory_hash=$(hashfile /dev/null)
file_error="$work/file-operation.stderr"
for id in "${FILE_IDS[@]}"; do
    printf 'FILE [%s]: listing files...\n' "$id" >&2
    var="FILE_$id"; root=${!var}
    recursive_var="FILE_RECURSIVE_$id"; recursive=${!recursive_var-1}
    [[ $recursive == 0 || $recursive == 1 ]]
    find_args=("$root" -mindepth 1)
    [[ $recursive == 1 ]] || find_args+=(-maxdepth 1)
    trees="FILE_EXCLUDE_TREES_$id[@]"
    for tree in "${!trees-}"; do
        [[ -n $tree ]] || continue
        excluded_dir="${root%/}/${tree%/}"
        # find -path では除外フォルダ名に含まれるパターン文字をリテラルとして扱う。
        excluded_dir=${excluded_dir//\\/\\\\}
        excluded_dir=${excluded_dir//\*/\\*}
        excluded_dir=${excluded_dir//\?/\\?}
        excluded_dir=${excluded_dir//\[/\\[}
        find_args+=(-type d -path "$excluded_dir" -prune -o)
    done
    [[ -d $root && ! -L $root ]]
    list_file_entries > "$work/entries.before"
    entry_count=0
    while IFS= read -r -d '' entry; do entry_count=$((entry_count + 1)); done < "$work/entries.before"
    entry_number=0
    next_file_progress=$SECONDS
    while IFS= read -r -d '' entry; do
        entry_number=$((entry_number + 1))
        if (( SECONDS >= next_file_progress || entry_number == entry_count )); then
            printf 'FILE [%s]: processing entry %s/%s...\n' "$id" "$entry_number" "$entry_count" >&2
            next_file_progress=$((SECONDS + 10))
        fi
        kind=${entry:0:1}
        file=${entry:1}
        relative=${file#"${root%/}/"}
        if [[ $kind == d ]]; then
            keyhex=$(hexkey "$id/$relative/")
            printf 'R|%s|%s\n' "$keyhex" "$directory_hash" >> "$work/records"
            continue
        fi
        if [[ $kind != f ]]; then
            printf 'Unsupported symbolic link or special file: %s\n' "$file" >&2
            exit 2
        fi
        keyhex=$(hexkey "$id/$relative")
        if ! before=$(stat -c '%Y:%s:%y:%z:%i' -- "$file" 2> "$file_error"); then
            record_file_permission_failure '情報取得' "$file_error" "$id/$relative" "$keyhex"
            continue
        fi
        comparison_path=$(aliased_path FILE "$id" "$relative")
        body_source=''
        hash_source=$file
        if is_text "$relative" || is_text "$comparison_path" || is_archive FILE "$id/$comparison_path"; then
            if ! copy_file_body "$file" 2> "$file_error"; then
                record_file_permission_failure 'コピー' "$file_error" "$id/$relative" "$keyhex"
                continue
            fi
            body_source="$work/asset"
            hash_source=$body_source
        fi
        if ! hash=$(hashfile "$hash_source" 2> "$file_error"); then
            record_file_permission_failure '読み込み' "$file_error" "$id/$relative" "$keyhex"
            continue
        fi
        if ! after=$(stat -c '%Y:%s:%y:%z:%i' -- "$file" 2> "$file_error"); then
            record_file_permission_failure '確認' "$file_error" "$id/$relative" "$keyhex"
            continue
        fi
        [[ $after == "$before" ]]
        if [[ -n $body_source ]]; then bodyfile F "$keyhex" "$hash" "$body_source"; fi
        printf 'F|%s|%s\n' "$keyhex" "$hash" >> "$work/records"
        printf 'U|F|%s|%s\n' "$keyhex" "${before%%:*}" >> "$work/records"
    done < "$work/entries.before"
    printf 'FILE [%s]: checking the file list again...\n' "$id" >&2
    list_file_entries > "$work/entries.after"
    cmp "$work/entries.before" "$work/entries.after"
    printf 'FILE [%s]: collection complete (%s entries).\n' "$id" "$entry_count" >&2
done

