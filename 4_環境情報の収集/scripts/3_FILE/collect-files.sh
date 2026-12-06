list_file_entries() {
    local entry file relative
    find "${find_args[@]}" -printf '%y%p\0' | while IFS= read -r -d '' entry; do
        file=${entry:1}
        relative=${file#"${root%/}/"}
        if [[ ${entry:0:1} == d ]]; then relative+='/'; fi
        if ! is_excluded FILE "$id" "$relative"; then printf '%s\0' "$entry"; fi
    done | sort -z
}
directory_hash=$(hashfile /dev/null)
for id in "${FILE_IDS[@]}"; do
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
    while IFS= read -r -d '' entry; do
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
        before=$(stat -c '%Y:%s:%y:%z:%i' -- "$file")
        keyhex=$(hexkey "$id/$relative")
        comparison_path=$(aliased_path FILE "$id" "$relative")
        if is_text "$relative" || is_text "$comparison_path" || is_archive FILE "$id/$comparison_path"; then
            cp -- "$file" "$work/asset"
            hash=$(hashfile "$work/asset")
            bodyfile F "$keyhex" "$hash" "$work/asset"
        else hash=$(hashfile "$file"); fi
        [[ $(stat -c '%Y:%s:%y:%z:%i' -- "$file") == "$before" ]]
        printf 'F|%s|%s\n' "$keyhex" "$hash" >> "$work/records"
        printf 'U|F|%s|%s\n' "$keyhex" "${before%%:*}" >> "$work/records"
    done < "$work/entries.before"
    list_file_entries > "$work/entries.after"
    cmp "$work/entries.before" "$work/entries.after"
done

