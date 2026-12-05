package dev.kipd0.workbench

internal fun isProjectComponent(value: String): Boolean =
    value.isNotEmpty() && value != "." && value != ".." &&
        value.none { it in "/\\*?[]" || it.isISOControl() }
