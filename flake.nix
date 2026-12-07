{
  description = "Sprout: a statically typed, functional-first language";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }:
    let
      lib = nixpkgs.lib;
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Only what the build reads, so an edit elsewhere (docs, tests) does not rebuild.
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./bootstrap/compile_driver.ll
          ./runtime
          ./stdlib
          ./scripts/check_clang_cpr.sh
          ./scripts/link_whole_program.sh
          ./scripts/sprout_launcher.sh
        ];
      };

      # clang 22: on x86_64 an older clang lowers the runtime's `__int128` returns in a way
      # the emitted IR does not match (scripts/check_clang_cpr.sh).
      sproutFor = pkgs:
        let
          llvm = pkgs.llvmPackages_22;
          darwinFlags = lib.optionalString pkgs.stdenv.hostPlatform.isDarwin
            "-framework Security -framework CoreFoundation";
        in
        llvm.stdenv.mkDerivation {
          pname = "sprout";
          # Not the commit hash: that would rebuild on every commit, docs-only ones included.
          version = "0-unstable";
          inherit src;

          nativeBuildInputs = [ llvm.llvm pkgs.makeWrapper ];

          buildPhase = ''
            runHook preBuild
            patchShebangs scripts
            bash scripts/check_clang_cpr.sh

            echo "==> stage-1 compiler from the committed IR seed"
            opt --passes=verify bootstrap/compile_driver.ll -o /dev/null
            mkdir -p build/rt
            clang bootstrap/compile_driver.ll runtime/*.c -O2 ${darwinFlags} -o build/compile_driver

            echo "==> sproutd (REPL)"
            build/compile_driver --emit-ir stdlib stdlib/compiler/sproutd_driver.sprout > build/sproutd.ll
            opt --passes=verify build/sproutd.ll -o /dev/null
            bash scripts/link_whole_program.sh build/sproutd.ll build/sproutd ${darwinFlags}

            echo "==> runtime objects for \`sprout run\` / \`sprout build\`"
            for c in runtime/*.c; do
              clang -O2 -c "$c" -o "build/rt/$(basename "$c" .c).o"
            done
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p $out/bin $out/libexec/sprout $out/lib/sprout/runtime
            cp -r stdlib $out/stdlib
            cp -r runtime $out/runtime
            cp build/compile_driver $out/libexec/sprout/compile_driver
            cp build/rt/*.o $out/lib/sprout/runtime/
            cp build/sproutd $out/bin/sproutd
            cp scripts/sprout_launcher.sh $out/bin/sprout
            chmod +x $out/bin/sprout

            # The REPL finds stdlib/ and runtime/ next to bin/ and runs `clang` from PATH.
            # The launcher takes clang from SPROUT_CLANG, so programs it runs see the user's PATH.
            wrapProgram $out/bin/sproutd --prefix PATH : ${llvm.clang}/bin
            wrapProgram $out/bin/sprout --set-default SPROUT_CLANG ${llvm.clang}/bin/clang
            runHook postInstall
          '';

          meta = {
            description = "Statically typed, functional-first language compiling to native code";
            homepage = "https://github.com/cthulhu666/sprout-lang";
            mainProgram = "sprout";
            platforms = systems;
          };
        };
    in
    {
      packages = forAllSystems (pkgs: rec {
        sprout = sproutFor pkgs;
        default = sprout;
      });

      apps = forAllSystems (pkgs:
        let sprout = self.packages.${pkgs.stdenv.hostPlatform.system}.sprout; in {
          default = {
            type = "app";
            program = "${sprout}/bin/sprout";
            meta.description = "Sprout: REPL with no arguments, `run`/`build` for a file";
          };
          repl = {
            type = "app";
            program = "${sprout}/bin/sproutd";
            meta.description = "Sprout REPL";
          };
        });

      # `nix flake check`: the installed commands work outside the repo, from a clean
      # environment (no stdenv variables, no SDKROOT), as after `nix shell`.
      checks = forAllSystems (pkgs:
        let
          sprout = self.packages.${pkgs.stdenv.hostPlatform.system}.sprout;
          path = lib.makeBinPath [ sprout pkgs.coreutils ];
        in {
          smoke = pkgs.runCommand "sprout-smoke" { } ''
            cd $(mktemp -d)
            mkdir home
            plain() { env -i PATH=${path} HOME=$PWD/home TMPDIR=$TMPDIR "$@"; }

            cp ${./examples/hello.sprout} hello.sprout
            test "$(plain sprout run hello.sprout)" = "hello from sprout"
            plain sprout build hello.sprout -o hello
            test "$(./hello)" = "hello from sprout"

            # `run` execs the program: its exit status and arguments pass through.
            printf 'import stdlib.argv as argv\nfn main() -> Int !{IO} =\n  match argv.all() with\n  | Ok args -> list_length(args) + 40\n  | Err _ -> 1\n' > status.sprout
            status=0; plain sprout run status.sprout a b || status=$?
            test "$status" = 42

            # A sibling import resolves from the file's directory, not the current one.
            mkdir app
            printf 'module util\n\nexport fn greet() -> String = "hi from util"\n' > app/util.sprout
            printf 'import util\nfn main() -> Unit !{IO} =\n  print(util.greet())\n' > app/main.sprout
            test "$(plain sprout run app/main.sprout)" = "hi from util"
            test "$(plain env CDPATH=/:. sprout run app/main.sprout)" = "hi from util"

            # A program named like a stdlib module may import it: a file cannot import itself.
            printf 'import json\nfn main() -> Unit !{IO} =\n  print(json.stringify(json.int(42)) |> result_with_default("?"))\n' > json.sprout
            test "$(plain sprout run json.sprout)" = "42"

            # The default output drops any extension and never overwrites the source.
            cp hello.sprout greet.spr
            plain sprout build greet.spr
            test "$(./greet)" = "hello from sprout"
            cp hello.sprout prog
            if plain sprout build prog; then echo "build overwrote its source" >&2; exit 1; fi
            cmp -s prog hello.sprout

            repl_out=$(printf '1 + 2\n' | plain sprout repl 2>&1) || true
            if [ "$repl_out" != 3 ]; then echo "piped REPL printed: $repl_out" >&2; exit 1; fi

            # Bare `sprout` says how to compile on stderr, then starts the REPL.
            bare_out=$(printf '1 + 2\n' | plain sprout 2>&1 >/dev/null) || true
            case "$bare_out" in *"sprout run <file>"*) ;; *) echo "bare sprout said: $bare_out" >&2; exit 1 ;; esac
            bare_stdout=$(printf '1 + 2\n' | plain sprout 2>/dev/null) || true
            if [ "$bare_stdout" != 3 ]; then echo "bare sprout REPL printed: $bare_stdout" >&2; exit 1; fi

            # sproutd exports the stdlib it found; REPL completion reads it (TAB crashed without).
            root_out=$(printf '%s\n' 'import stdlib.env as env' \
              'fn root() -> String !{IO} = match env.get("SPROUT_STDLIB_ROOT") with | Ok (Just r) -> r | _ -> "unset"' \
              'print(root())' | plain sproutd 2>&1) || true
            case "$root_out" in *${sprout}/bin/../stdlib*) ;; *) echo "REPL saw: $root_out" >&2; exit 1 ;; esac
            touch $out
          '';
        });
    };
}
