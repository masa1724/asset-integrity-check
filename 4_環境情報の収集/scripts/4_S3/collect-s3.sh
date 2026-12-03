for id in "${S3_IDS[@]}"; do
    var="S3_$id"; uri=${!var}; location=${uri#s3://}
    [[ $uri == s3://*/* ]]
    bucket=${location%%/*}; prefix=${location#*/}
    [[ -n $bucket && ( -z $prefix || $prefix == */ ) ]]
    # AWS text output is safe only after excluding keys containing row/column separators.
    bad=$(aws "${aws_args[@]}" s3api list-objects-v2 --bucket "$bucket" --prefix "$prefix" --query 'length(Contents[?contains(Key, `"\n"`) || contains(Key, `"\r"`) || contains(Key, `"\t"`)] || `[]`)' --output text)
    while IFS= read -r bad_count; do [[ $bad_count == 0 ]]; done <<< "$bad"
    aws "${aws_args[@]}" s3api list-objects-v2 --bucket "$bucket" --prefix "$prefix" --query 'Contents[].[Key,ETag,Size]' --output text > "$work/s3.before"
    while IFS=$'\t' read -r key etag size; do
        [[ -n $key ]] || continue
        # An empty AWS result is the single word None; a real key named None is valid.
        if [[ $key == None && -z $etag && -z $size ]]; then continue; fi
        [[ $size =~ ^[0-9]+$ && -n $etag ]]
        aws "${aws_args[@]}" s3api get-object --bucket "$bucket" --key "$key" --if-match "$etag" "$work/object" > /dev/null
        [[ $(stat -c %s "$work/object") == "$size" ]]
        keyhex=$(hexkey "$id/${key#"$prefix"}")
        hash=$(hashfile "$work/object")
        kind=S
        if [[ $key == */ && $size == 0 ]]; then kind=Z; fi
        printf '%s|%s|%s\n' "$kind" "$keyhex" "$hash" >> "$work/records"
        if [[ $kind == S ]] && is_text "$key"; then bodyfile S "$keyhex" "$hash" "$work/object"; fi
    done < "$work/s3.before"
    aws "${aws_args[@]}" s3api list-objects-v2 --bucket "$bucket" --prefix "$prefix" --query 'Contents[].[Key,ETag,Size]' --output text > "$work/s3.after"
    cmp "$work/s3.before" "$work/s3.after"
done
