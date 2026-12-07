# Shared build selection for the outer wrapper and the two guest builders.
STANDARDS_BUILD_GROUPS="io accelerators memory termination elf layout guard library runtime runtime-lld"

normalize_build_groups() {
    local requested=$1 group normalized="" selected
    local words=()
    read -r -a words <<< "${requested//$'\n'/ }"
    if (( ${#words[@]} == 0 )); then
        echo "BUILD_GROUPS selects no groups" >&2
        return 2
    fi
    for group in "${words[@]}"; do
        if [[ " $STANDARDS_BUILD_GROUPS " != *" $group "* ]]; then
            echo "Unknown BUILD_GROUPS group: $group" >&2
            return 2
        fi
    done
    for group in $STANDARDS_BUILD_GROUPS; do
        for selected in "${words[@]}"; do
            if [[ "$group" == "$selected" ]]; then
                normalized="${normalized:+$normalized }$group"
                break
            fi
        done
    done
    printf '%s\n' "$normalized"
}

group_selected() {
    [[ " $1 " == *" $2 "* ]]
}
