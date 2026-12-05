package dev.kipd0.workbench

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProjectPathTest {
    @Test fun rejectsTraversalGlobsAndControlCharacters() {
        listOf("", ".", "..", "../file", "a/b", "a\\b", "a*b", "a?b", "[a]", "a\u0000b", "a\nb")
            .forEach { assertFalse(it, isProjectComponent(it)) }
    }

    @Test fun acceptsOrdinaryTermuxNames() {
        listOf("main.kt", ".gitignore", "Makefile", "source code", "port's notes", "日本語")
            .forEach { assertTrue(it, isProjectComponent(it)) }
    }
}
