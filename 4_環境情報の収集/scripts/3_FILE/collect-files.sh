for id in "${FILE_IDS[@]}"; do
    var="FILE_$id"; root=${!var}
    recursive_var="FILE_RECURSIVE_$id"; recursive=${!recursive_var-1}
    [[ $recursive == 0 || $recursive == 1 ]]
    find_args=("$root" -mindepth 1)
    [[ $recursive == 1 ]] || find_args+=(-maxdepth 1)
    [[ -d $root && ! -L $root ]]
    # Fail on symbolic links and special files rather than silently skipping assets.
    find "${find_args[@]}" ! -type d ! -type f -print0 > "$work/special"
    [[ ! -s $work/special ]]
    find "${find_args[@]}" -type f -print0 | sort -z > "$work/files.before"
    while IFS= read -r -d '' file; do
        relative=${file#"${root%/}/"}
        before=$(stat -c '%Y:%s:%y:%z:%i' -- "$file")
        keyhex=$(hexkey "$id/$relative")
        if is_text "$relative" || is_archive FILE "$id/$relative"; then
            cp -- "$file" "$work/asset"
            hash=$(hashfile "$work/asset")
            bodyfile F "$keyhex" "$hash" "$work/asset"
        else hash=$(hashfile "$file"); fi
        [[ $(stat -c '%Y:%s:%y:%z:%i' -- "$file") == "$before" ]]
        printf 'F|%s|%s\n' "$keyhex" "$hash" >> "$work/records"
        printf 'U|F|%s|%s\n' "$keyhex" "${before%%:*}" >> "$work/records"
    done < "$work/files.before"
    find "${find_args[@]}" -type f -print0 | sort -z > "$work/files.after"
    cmp "$work/files.before" "$work/files.after"
done

