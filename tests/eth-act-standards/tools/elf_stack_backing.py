def whole_stack_load_base(segments, profile) -> int | None:
    """Match one exact zero-file-size RW PT_LOAD over the nonempty declared stack.

    Rows are (p_type, p_flags, p_vaddr, p_filesz, p_memsz). This is only test
    applicability while stack backing is undecided, not an admission rule.
    """
    stack = profile["stack"]
    size = int(stack["size"], 0)
    if not size:
        return None
    base = int(stack["base"], 0)
    match = (1, 6, base, 0, size)
    return base if sum(row == match for row in segments) == 1 else None
