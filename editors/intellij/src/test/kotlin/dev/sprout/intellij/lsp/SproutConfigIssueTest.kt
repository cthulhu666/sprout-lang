package dev.sprout.intellij.lsp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * The banner's decision, tested as a pure function over values — no IDE fixture, same shape
 * as [SproutSettingsTest].
 *
 * Both cases here were observed in a real session on 2026-08-18: opening
 * `~/GameDev/uncharted-suns` in RubyMine produced no diagnostics and no navigation at all,
 * because the toolchain sat in an unrelated tree that [SproutSettings.detectFrom] cannot
 * reach and nothing had been configured. Configuring the two paths would then have exposed
 * the second case, since every `loam.*` import needs a package root.
 */
class SproutConfigIssueTest {

  @get:Rule
  val tmp = TemporaryFolder()

  /** What `stdlibTopLevelNames` would find in a stdlib with these modules and directories. */
  private val stdlibNames = setOf("math", "string", "compiler", "prelude", "test", "tui")

  /** Only nullness matters to the decision, so no filesystem is involved. */
  private val toolchain = SproutSettings.Resolved(File("/sprout/build/sproutd"), File("/sprout/stdlib"))

  private val gameFile = """
      module game.audio_state

      import stdlib.test (TestState)
      import loam.audio as audio
      import loam.mixer (Mix, unity)

      fn play() -> Unit = audio.load_sound("x")
  """.trimIndent()

  @Test
  fun `no toolchain outranks everything else`() {
    // Reported first because it is the stronger failure: without a server, the package-root
    // question cannot even arise. Naming the lesser one would send the user to fix the
    // wrong field.
    assertEquals(SproutConfigIssue.ToolchainMissing, diagnoseConfig(null, listOf("/game"), gameFile, stdlibNames))
    assertEquals(SproutConfigIssue.ToolchainMissing, diagnoseConfig(null, emptyList(), "module m\n", stdlibNames))
  }

  @Test
  fun `a configured project with roots has no issue`() {
    assertNull(diagnoseConfig(toolchain, listOf("/game"), gameFile, stdlibNames))
  }

  @Test
  fun `stdlib-only imports need no package root`() {
    val src = "module m\n\nimport stdlib.math (pi)\nimport stdlib.compiler.parser as parser\n"
    assertNull(diagnoseConfig(toolchain, emptyList(), src, stdlibNames))
  }

  @Test
  fun `dotted non-stdlib imports without a root are reported`() {
    assertEquals(
      SproutConfigIssue.PackageRootsMissing(listOf("loam.audio", "loam.mixer")),
      diagnoseConfig(toolchain, emptyList(), gameFile, stdlibNames),
    )
  }

  @Test
  fun `a bare stdlib name resolves under the stdlib root`() {
    // resolve_module_path sends a name whose first segment the stdlib owns to the stdlib
    // root, so it is not evidence of a missing package root.
    assertEquals(emptyList<String>(), unresolvableImports("module m\n\nimport prelude\n", stdlibNames))
  }

  @Test
  fun `a bare name the stdlib does not own needs a package root`() {
    // Before the stdlib owned its names this resolved to <stdlib_root>/<name>.sprout.
    assertEquals(listOf("loam"), unresolvableImports("module m\n\nimport loam\n", stdlibNames))
  }

  @Test
  fun `a short stdlib import needs no package root`() {
    val src = "module m\n\nimport math.int (product)\nimport compiler.ast as ast\nimport tui.app\n"
    assertEquals(emptyList<String>(), unresolvableImports(src, stdlibNames))
  }

  @Test
  fun `only the first segment decides`() {
    // `stdlib` alone is not a stdlib name, and `mathx` merely starts like one.
    val src = "module m\n\nimport stdlib\nimport mathx.int\nimport math.int\n"
    assertEquals(listOf("stdlib", "mathx.int"), unresolvableImports(src, stdlibNames))
  }

  @Test
  fun `a stdlib that cannot be listed judges nothing`() {
    // An empty set would flag every bare stdlib import, so null means "do not guess".
    assertNull(diagnoseConfig(toolchain, emptyList(), gameFile, null))
  }

  @Test
  fun `stdlib top-level names are file stems and directories`() {
    val stdlib = tmp.newFolder("stdlib")
    File(stdlib, "list.sprout").writeText("module stdlib.list\n")
    File(stdlib, "math.sprout").writeText("module stdlib.math\n")
    File(stdlib, "math").mkdirs()
    File(stdlib, "tui").mkdirs()
    File(stdlib, "notes.txt").writeText("not a module")
    File(stdlib, ".git").mkdirs()
    assertEquals(setOf("list", "math", "tui"), stdlibTopLevelNames(stdlib))
  }

  @Test
  fun `an unlistable stdlib directory is null, not empty`() {
    assertNull(stdlibTopLevelNames(File(tmp.root, "no-such-stdlib")))
  }

  @Test
  fun `a commented-out import is not an import`() {
    // collect_imports has been broken by exactly this before; see the Sprout-side fix.
    val src = "module m\n\n# import loam.audio as audio\n  # import loam.mixer\n"
    assertEquals(emptyList<String>(), unresolvableImports(src, stdlibNames))
  }

  @Test
  fun `the scan stops at the first declaration`() {
    // Bounds the scan to the header, so an `import`-shaped line inside a multi-line backtick
    // template cannot masquerade as one. Safe because no file in stdlib, examples, tests or
    // uncharted-suns places an import after a declaration — measured, not assumed.
    val src = """
        module m

        import stdlib.math (pi)

        fn doc() -> String = `
        import loam.smuggled
        `
    """.trimIndent()
    assertEquals(emptyList<String>(), unresolvableImports(src, stdlibNames))
  }

  @Test
  fun `a repeated import is named once`() {
    val src = "module m\n\nimport loam.mixer (Mix)\nimport loam.mixer (Voice)\nimport loam.audio\n"
    assertEquals(listOf("loam.mixer", "loam.audio"), unresolvableImports(src, stdlibNames))
  }

  @Test
  fun `an aliased import is stripped to its module name`() {
    assertEquals(listOf("loam.audio"), unresolvableImports("module m\n\nimport loam.audio as audio\n", stdlibNames))
  }

  @Test
  fun `a selective import is stripped to its module name`() {
    assertEquals(listOf("loam.mixer"), unresolvableImports("module m\n\nimport loam.mixer (Mix, unity)\n", stdlibNames))
    // No space before the parenthesis is still the same import.
    assertEquals(listOf("loam.mixer"), unresolvableImports("module m\n\nimport loam.mixer(Mix)\n", stdlibNames))
  }
}
