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

      # `nix flake check`: the installed commands work outside the repo.
      checks = forAllSystems (pkgs:
        let sprout = self.packages.${pkgs.stdenv.hostPlatform.system}.sprout; in {
          smoke = pkgs.runCommand "sprout-smoke" { nativeBuildInputs = [ sprout ]; } ''
            cd $(mktemp -d)
            cp ${./examples/hello.sprout} hello.sprout
            test "$(sprout run hello.sprout)" = "hello from sprout"
            sprout build hello.sprout -o hello
            test "$(./hello)" = "hello from sprout"

            # A sibling import resolves from the file's directory, not the current one.
            mkdir app
            printf 'module util\n\nexport fn greet() -> String = "hi from util"\n' > app/util.sprout
            printf 'import util\nfn main() -> Unit !{IO} =\n  print(util.greet())\n' > app/main.sprout
            test "$(sprout run app/main.sprout)" = "hi from util"
            test "$(CDPATH=/:. sprout run app/main.sprout)" = "hi from util"

            # The default output drops any extension and never overwrites the source.
            cp hello.sprout greet.spr
            sprout build greet.spr
            test "$(./greet)" = "hello from sprout"
            cp hello.sprout prog
            if sprout build prog; then echo "build overwrote its source" >&2; exit 1; fi
            cmp -s prog hello.sprout

            test "$(printf '1 + 2\n' | sprout repl)" = "3"
            touch $out
          '';
        });
    };
}
