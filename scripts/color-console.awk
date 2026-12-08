# Renderer della sola console, dopo filtro e tee. Il log resta senza ANSI.
# Prima gli esiti strutturati del runner, mai la parola "failed" da sola.
{
    line = $0
    sub(/\r$/, "", line)
    s = tolower(line)
    color = ""
    if (s ~ /^[[:space:]]*total (assertions )?failed[^:]*:[[:space:]]*[0-9,]+[[:space:]]*\/[[:space:]]*[0-9,]+([[:space:]]|$)/) {
        if (s ~ /:[[:space:]]*0[[:space:]]*\/[[:space:]]*[0-9,]+([[:space:]]|$)/) color = "94"
        else color = "31"
    } else if (s ~ /^[[:space:]]*[0-9,]+ unfreed memory blocks([[:space:]]|:|$)/) {
        if (s ~ /^[[:space:]]*0 unfreed memory blocks([[:space:]]|:|$)/) color = "94"
        else color = "31"
    } else if (s ~ /^[[:space:]]*-[[:space:]].*: [0-9,]+ assertions? passed([[:space:]]|$)/ ||
               s ~ /^!?[[:space:]]*all tests passed successfully\.?[[:space:]]*$/ ||
               s ~ /\.\.\. ok[[:space:]]*$/ || s ~ /^ok[[:space:]]*$/ ||
               s ~ /^===== .* pass =====$/ || s ~ /^build ok:/) color = "32"
    else if (s ~ /^product_exit=[0-9]+ smtp_exit=[0-9]+$/) {
        if (s == "product_exit=0 smtp_exit=0") color = "94"
        else color = "31"
    } else if (s == "load pass") color = "32"
    else if (s ~ /^[[:space:]]*!/ || s ~ /: #[0-9]+[[:space:]]+!/ ||
             s ~ /\.\.\. (fail|error)[[:space:]]*$/ ||
             s ~ /^(fail|error):/ || s ~ /^failed \(.*\)/ ||
             s ~ /^===== .* fail(ed)? =====$/ ||
             s ~ /(^|[[:space:]])(error|fatal):/ ||
             s ~ /(^|[[:space:]])fatal error([[:space:]]|:|$)/) color = "31"
    else if (s ~ /(^|[[:space:]])warning(:|[[:space:]]|$)/ ||
             s ~ /^[[:space:]]*[0-9]+ warning\(s\) issued/) color = "33"
    else if (s ~ /^[[:space:]]*[0-9,]+ lines compiled/ || s ~ /^(native_result|runtime_result|consumer_result) / || s ~ /^sqlite_version=/) color = "94"
    else if (s ~ /^===== /) color = "36"
    else if (s ~ /^compiling / || s ~ /^linking /) color = "90"
    if (color != "") printf "\033[%sm%s\033[0m\n", color, line
    else print line
    fflush()
}
