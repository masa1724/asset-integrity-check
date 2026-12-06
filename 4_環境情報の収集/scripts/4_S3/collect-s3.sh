snapshot_s3_objects() {
    local destination=$1 bad bad_count child relative etag size modified extra key row
    local -a list_args=(s3api list-objects-v2 --bucket "$bucket" --prefix "$prefix")
    [[ $recursive == 1 ]] || list_args+=(--delimiter /)
    # Validate row/column separators before reading AWS text output as TSV.
    bad=$(aws "${list_args[@]}" --query 'length(Contents[?contains(Key, `"\n"`) || contains(Key, `"\r"`) || contains(Key, `"\t"`)] || `[]`)' --output text)
    while IFS= read -r bad_count; do [[ $bad_count == 0 ]]; done <<< "$bad"
    aws "${list_args[@]}" --query 'Contents[].[Key,ETag,Size,LastModified]' --output text > "$destination.raw"
    if [[ $recursive == 0 ]]; then
        bad=$(aws "${list_args[@]}" --query 'length(CommonPrefixes[?contains(Prefix, `"\n"`) || contains(Prefix, `"\r"`) || contains(Prefix, `"\t"`)] || `[]`)' --output text)
        while IFS= read -r bad_count; do [[ $bad_count == 0 ]]; done <<< "$bad"
        aws "${list_args[@]}" --query 'CommonPrefixes[].[Prefix]' --output text > "$work/s3.prefixes"
        while IFS= read -r child; do
            [[ -n $child && $child != None ]] || continue
            [[ $child == "$prefix"* && $child == */ ]]
            relative=${child#"$prefix"}
            [[ -n $relative && ${relative%/} != */* ]]
            if is_excluded S3 "$id" "$relative"; then continue; fi
            # Delimiter results hide folder-marker objects inside CommonPrefixes.
            # HEAD the immediate prefix itself, never list its descendants.
            if aws s3api head-object --bucket "$bucket" --key "$child" --query '[ETag,ContentLength,LastModified]' --output text > "$work/s3.marker" 2> "$work/s3.marker.error"; then
                IFS=$'\t' read -r etag size modified extra < "$work/s3.marker"
                [[ -n $etag && $size =~ ^[0-9]+$ && -z $extra ]]
                printf '%s\t%s\t%s\t%s\n' "$child" "$etag" "$size" "$modified" >> "$destination.raw"
            elif ! grep -Eq '^An error occurred \((404|NoSuchKey|NotFound)\) when calling the HeadObject operation:' "$work/s3.marker.error"; then
                cat "$work/s3.marker.error" >&2
                return 2
            fi
        done < "$work/s3.prefixes"
    fi
    while IFS= read -r row; do
        key=${row%%$'\t'*}
        if ! is_excluded S3 "$id" "${key#"$prefix"}"; then printf '%s\n' "$row"; fi
    done < "$destination.raw" | sort > "$destination"
}

for id in "${S3_IDS[@]}"; do
    var="S3_$id"; uri=${!var}; location=${uri#s3://}
    recursive_var="S3_RECURSIVE_$id"; recursive=${!recursive_var-1}
    [[ $recursive == 0 || $recursive == 1 ]]
    [[ $uri == s3://*/* ]]
    bucket=${location%%/*}; prefix=${location#*/}
    [[ -n $bucket && ( -z $prefix || $prefix == */ ) ]]
    snapshot_s3_objects "$work/s3.before"
    while IFS=$'\t' read -r key etag size modified; do
        [[ -n $key ]] || continue
        # An empty AWS result is the single word None; a real key named None is valid.
        if [[ $key == None && -z $etag && -z $size ]]; then continue; fi
        [[ $size =~ ^[0-9]+$ && -n $etag ]]
        aws s3api get-object --bucket "$bucket" --key "$key" --if-match "$etag" "$work/object" > /dev/null
        [[ $(stat -c %s "$work/object") == "$size" ]]
        keyhex=$(hexkey "$id/${key#"$prefix"}")
        hash=$(hashfile "$work/object")
        kind=S
        if [[ $key == */ && $size == 0 ]]; then kind=Z; fi
        printf '%s|%s|%s\n' "$kind" "$keyhex" "$hash" >> "$work/records"
        if [[ -n $modified && $modified != None ]] && modified_epoch=$(date -u -d "$modified" +%s 2>/dev/null); then
            printf 'U|%s|%s|%s\n' "$kind" "$keyhex" "$modified_epoch" >> "$work/records"
        fi
        if [[ $kind == S ]]; then
            comparison_path=$(aliased_path S3 "$id" "${key#"$prefix"}")
            if is_text "$key" || is_text "$comparison_path" || is_archive S3 "$id/$comparison_path"; then
                bodyfile S "$keyhex" "$hash" "$work/object"
            fi
        fi
    done < "$work/s3.before"
    snapshot_s3_objects "$work/s3.after"
    cmp "$work/s3.before" "$work/s3.after"
done
