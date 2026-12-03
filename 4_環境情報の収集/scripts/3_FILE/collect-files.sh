for id in "${FILE_IDS[@]}"; do
    var="FILE_$id"; root=${!var}
    [[ -d $root && ! -L $root ]]
    # Fail on symbolic links and special files rather than silently skipping assets.
    find "$root" -mindepth 1 ! -type d ! -type f -print0 > "$work/special"
    [[ ! -s $work/special ]]
    find "$root" -type f -print0 | sort -z > "$work/files.before"
    while IFS= read -r -d '' file; do
        relative=${file#"${root%/}/"}
        before=$(stat -c '%s:%y:%z:%i' -- "$file")
        keyhex=$(hexkey "$id/$relative")
        if is_text "$relative"; then
            cp -- "$file" "$work/asset"
            hash=$(hashfile "$work/asset")
            bodyfile F "$keyhex" "$hash" "$work/asset"
        else hash=$(hashfile "$file"); fi
        [[ $(stat -c '%s:%y:%z:%i' -- "$file") == "$before" ]]
        printf 'F|%s|%s\n' "$keyhex" "$hash" >> "$work/records"
    done < "$work/files.before"
    find "$root" -type f -print0 | sort -z > "$work/files.after"
    cmp "$work/files.before" "$work/files.after"
done

