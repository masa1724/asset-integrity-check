head_s3_object() {
    local key=$1 etag size modified extra
    if aws s3api head-object --bucket "$bucket" --key "$key" --query '[ETag,ContentLength,LastModified]' --output text > "$work/s3.head" 2> "$work/s3.head.error"; then
        IFS=$'\t' read -r etag size modified extra < "$work/s3.head" || return 2
        [[ -n $etag && $size =~ ^[0-9]+$ && -z $extra ]] || return 2
        printf '%s\t%s\t%s\t%s\n' "$key" "$etag" "$size" "$modified"
    elif ! grep -Eq '^An error occurred \((404|NoSuchKey|NotFound)\) when calling the HeadObject operation:' "$work/s3.head.error"; then
        cat "$work/s3.head.error" >&2
        return 2
    fi
}

snapshot_s3_objects() {
    local destination=$1 phase=$2 bad bad_count child relative key row entry
    local paths="S3_INCLUDE_PATHS_${id}[@]" trees="S3_INCLUDE_TREES_${id}[@]"
    local -a included_trees=("${!trees-}")
    printf 'S3 [%s]: %s...\n' "$id" "$phase" >&2
    if [[ $has_include == 1 && -z ${included_trees[0]-} ]]; then
        : > "$destination.raw"
        for entry in "${!paths-}"; do
            relative=${entry#"$id/"}
            [[ $recursive == 1 || ${relative%/} != */* ]] || continue
            is_selected S3 "$id" "$relative" || continue
            key=$prefix$relative
            [[ -n $key ]] || continue
            head_s3_object "$key" >> "$destination.raw" || return $?
        done
        sort "$destination.raw" > "$destination"
        return
    fi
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
        printf 'S3 [%s]: checking immediate folder markers...\n' "$id" >&2
        while IFS= read -r child; do
            [[ -n $child && $child != None ]] || continue
            [[ $child == "$prefix"* && $child == */ ]]
            relative=${child#"$prefix"}
            [[ -n $relative && ${relative%/} != */* ]]
            is_selected S3 "$id" "$relative" || continue
            # Delimiter results hide folder-marker objects inside CommonPrefixes.
            # HEAD the immediate prefix itself, never list its descendants.
            head_s3_object "$child" >> "$destination.raw" || return $?
        done < "$work/s3.prefixes"
    fi
    while IFS= read -r row; do
        # AWS CLI may print None for an empty list. Real objects have additional TSV fields.
        [[ -n $row && $row != None ]] || continue
        key=${row%%$'\t'*}
        if is_selected S3 "$id" "${key#"$prefix"}"; then printf '%s\n' "$row"; fi
    done < "$destination.raw" | sort > "$destination"
}

count_s3_bulk_files() {
    # S3 keys can name both a file and a directory, or contain components that Linux resolves specially.
    awk -F '\t' -v prefix_length="${#prefix}" -v work_length="${#work}" '
        $3 == "0" && $1 ~ /\/$/ { next }
        {
            count++
            path = substr($1, prefix_length + 1)
            if (path == "" || length(path) + work_length + 40 > 4095 || files[path]++) unsafe = 1
            parts = split(path, segment, "/")
            parent = ""
            for (i = 1; i <= parts; i++) {
                name = segment[i]
                if (name == "" || name == "." || name == ".." || length(name) > 255) unsafe = 1
                parent = (i == 1 ? name : parent "/" name)
                if (i < parts) directories[parent] = 1
            }
        }
        END {
            for (path in files) if (path in directories) unsafe = 1
            print (unsafe ? -1 : count + 0)
        }
    ' "$1"
}

s3_literal_filter() {
    local pattern=$1
    pattern=${pattern//\[/[[]}
    pattern=${pattern//\*/[*]}
    pattern=${pattern//\?/[?]}
    printf '%s' "$pattern"
}

download_s3_files() {
    local target=$1 entry paths="S3_EXCLUDE_PATHS_${id}[@]" trees="S3_EXCLUDE_TREES_${id}[@]"
    local -a args=(s3 cp "$uri" "$target/" --recursive --only-show-errors)
    if [[ $recursive == 0 ]]; then args+=(--exclude '*/*'); fi
    # Keep special path components out even if new keys appear after the first listing.
    args+=(--exclude '' --exclude '.' --exclude '..' --exclude './*' --exclude '../*'
           --exclude '*/.' --exclude '*/..' --exclude '*/./*' --exclude '*/../*'
           --exclude '[/]*' --exclude '*//*' --exclude '*/')
    for entry in "${!paths-}"; do
        [[ -n $entry ]] || continue
        args+=("--exclude=$(s3_literal_filter "${entry#"$id/"}")")
    done
    for entry in "${!trees-}"; do
        [[ -n $entry ]] || continue
        args+=("--exclude=$(s3_literal_filter "$entry")*")
    done
    aws "${args[@]}"
}

for id in "${S3_IDS[@]}"; do
    var="S3_$id"; uri=${!var}; location=${uri#s3://}
    recursive_var="S3_RECURSIVE_$id"; recursive=${!recursive_var-1}
    include_var="S3_HAS_INCLUDE_$id"; has_include=${!include_var-0}
    [[ $recursive == 0 || $recursive == 1 ]]
    [[ $uri == s3://*/* ]]
    bucket=${location%%/*}; prefix=${location#*/}
    [[ -n $bucket && ( -z $prefix || $prefix == */ ) ]]
    snapshot_s3_objects "$work/s3.before" 'listing objects'
    object_count=$(wc -l < "$work/s3.before")
    object_number=0
    next_progress=$SECONDS
    printf 'S3 [%s]: %s object(s) to collect.\n' "$id" "$object_count" >&2
    download_dir=''
    bulk_files=$(count_s3_bulk_files "$work/s3.before")
    if [[ $has_include == 1 ]] && (( bulk_files > 0 )); then bulk_files=-1; fi
    # AWS CLI includes the source prefix in its filter pattern.
    case $prefix in *'*'*|*'?'*|*'['*) if (( bulk_files > 0 )); then bulk_files=-1; fi ;; esac
    if (( bulk_files > 0 )); then
        download_dir=$(mktemp -d -- "$work/s3-download.XXXXXX")
        printf 'S3 [%s]: downloading %s file(s) in one operation...\n' "$id" "$bulk_files" >&2
        download_s3_files "$download_dir" || {
            status=$?
            printf 'MC_ERROR: S3 [%s] の一括取得に失敗しました（終了コード %s）。\n' "$id" "$status" >&2
            exit "$status"
        }
    elif (( bulk_files < 0 )); then
        printf 'S3 [%s]: downloading objects individually...\n' "$id" >&2
    fi
    while IFS=$'\t' read -r key etag size modified; do
        [[ -n $key && $size =~ ^[0-9]+$ && -n $etag ]]
        object_number=$((object_number + 1))
        if (( SECONDS >= next_progress || object_number == object_count )); then
            printf 'S3 [%s]: processing object %s/%s (%s bytes)...\n' "$id" "$object_number" "$object_count" "$size" >&2
            next_progress=$((SECONDS + 15))
        fi
        relative=${key#"$prefix"}
        kind=S
        if [[ $key == */ && $size == 0 ]]; then
            kind=Z
            object_file=/dev/null
        else
            if [[ -n $download_dir ]]; then
                object_file="$download_dir/$relative"
            else
                object_file="$work/object"
                aws s3api get-object --bucket "$bucket" --key "$key" --if-match "$etag" "$object_file" > /dev/null || {
                    status=$?
                    printf 'MC_ERROR: S3 [%s] のオブジェクト %s/%s を読み取れませんでした（終了コード %s）。\n' "$id" "$object_number" "$object_count" "$status" >&2
                    exit "$status"
                }
            fi
            if [[ ! -f $object_file || -L $object_file || $(stat -c %s -- "$object_file") != "$size" ]]; then
                printf 'MC_ERROR: S3 [%s] のオブジェクト %s/%s が見つからないか、サイズが一覧と一致しません。\n' "$id" "$object_number" "$object_count" >&2
                exit 2
            fi
        fi
        keyhex=$(hexkey "$id/$relative")
        hash=$(hashfile "$object_file")
        printf '%s|%s|%s\n' "$kind" "$keyhex" "$hash" >> "$work/records"
        if [[ -n $modified && $modified != None ]] && modified_epoch=$(date -u -d "$modified" +%s 2>/dev/null); then
            printf 'U|%s|%s|%s\n' "$kind" "$keyhex" "$modified_epoch" >> "$work/records"
        fi
        if [[ $kind == S ]]; then
            comparison_path=$(aliased_path S3 "$id" "$relative")
            if is_text "$key" || is_text "$comparison_path" || is_archive S3 "$id/$comparison_path"; then
                bodyfile S "$keyhex" "$hash" "$object_file"
            fi
            rm -f -- "$object_file"
        fi
    done < "$work/s3.before"
    snapshot_s3_objects "$work/s3.after" 'checking the object list again'
    cmp -s "$work/s3.before" "$work/s3.after" || {
        status=$?
        printf 'MC_ERROR: S3 [%s] の一覧が収集中に変わったか、照合できませんでした。\n' "$id" >&2
        exit "$status"
    }
    if [[ -n $download_dir ]]; then
        leftover=$(find "$download_dir" -mindepth 1 ! -type d -print -quit)
        if [[ -n $leftover ]]; then
            printf 'MC_ERROR: S3 [%s] の一括取得結果に想定外のファイルがあります。\n' "$id" >&2
            exit 2
        fi
    fi
    printf 'S3 [%s]: collection complete (%s objects).\n' "$id" "$object_count" >&2
done
