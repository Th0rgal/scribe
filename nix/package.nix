{ lib
, stdenv
, fetchurl
, autoPatchelfHook
, pkg-config
, makeWrapper
, gnutar
, zstd
, clang
, lld
, binutils
, python3
, curl
, wayland
, libxkbcommon
, freetype
, harfbuzz
, fontconfig
, vulkan-loader
, glib-networking
, lean-ui
, leanui-webview-host
}:

let
  leanVersion = "4.36.0";
  leanArchiveSpec = {
    x86_64-linux = {
      artifact = "lean-${leanVersion}-linux.tar.zst";
      sha256 = "2b7ab1ed8b92d2e6abfaf41344823b510064dbc9c0260cac73eb496ab2dea6eb";
    };
    aarch64-linux = {
      artifact = "lean-${leanVersion}-linux_aarch64.tar.zst";
      sha256 = "35471998152191ef809418ce5bf61f8fc5f209e5e3be05b48bdc4949fdb3e726";
    };
  }.${stdenv.hostPlatform.system}
    or (throw "Unsupported system for Lean ${leanVersion}: ${stdenv.hostPlatform.system}");

  leanToolchain = stdenv.mkDerivation {
    pname = "lean4-bin";
    version = leanVersion;
    src = fetchurl {
      url = "https://github.com/leanprover/lean4/releases/download/v${leanVersion}/${leanArchiveSpec.artifact}";
      inherit (leanArchiveSpec) sha256;
    };
    nativeBuildInputs = [ gnutar zstd autoPatchelfHook ];
    buildInputs = [ stdenv.cc.cc.lib ];
    dontConfigure = true;
    dontBuild = true;
    unpackPhase = ''
      runHook preUnpack
      mkdir -p "$out"
      tar --zstd -xf "$src" --strip-components=1 -C "$out"
      runHook postUnpack
    '';
    installPhase = ''
      runHook preInstall
      test -x "$out/bin/lean"
      test -x "$out/bin/lake"
      runHook postInstall
    '';
  };

  scribe-locald = python3.pkgs.buildPythonApplication {
    pname = "scribe-locald";
    version = "0.2.0";
    pyproject = true;
    src = ../desktop/daemon;
    nativeBuildInputs = [ python3.pkgs.setuptools ];
    nativeCheckInputs = [ python3.pkgs.pytestCheckHook ];
    enabledTestPaths = [ "tests" ];
  };

  scribeShell = stdenv.mkDerivation {
    pname = "scribe-shell";
    version = "0.2.0";
    src = ../desktop/lean;

    nativeBuildInputs = [ pkg-config clang lld binutils ];
    buildInputs = [
      wayland
      libxkbcommon
      freetype
      harfbuzz
      fontconfig
    ];

    dontConfigure = true;

    buildPhase = ''
      runHook preBuild
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      export PATH="${clang}/bin:${lld}/bin:${binutils}/bin:${leanToolchain}/bin:$PATH"
      export CC="${clang}/bin/clang"
      export LEAN_CC="${clang}/bin/clang"
      export LEANUI_TEXT_CFLAGS="$(pkg-config --cflags freetype2 harfbuzz fontconfig)"
      export CPATH="${lib.makeSearchPathOutput "dev" "include" [ wayland libxkbcommon freetype harfbuzz fontconfig ]}''${CPATH:+:$CPATH}"
      export LIBRARY_PATH="${leanToolchain}/lib:${lib.makeLibraryPath [ wayland libxkbcommon freetype harfbuzz fontconfig ]}''${LIBRARY_PATH:+:$LIBRARY_PATH}"

      mkdir -p .lake/packages
      cp -r --no-preserve=mode,ownership ${lean-ui} .lake/packages/lean-ui
      chmod -R u+w .lake/packages/lean-ui

      lake build scribe-shell
      lake build ScribeDesktopSpec
      runHook postBuild
    '';

    doCheck = true;
    checkPhase = ''
      runHook preCheck
      ./.lake/build/bin/scribe-shell --self-test
      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin"
      install -m 0755 .lake/build/bin/scribe-shell "$out/bin/scribe-shell"
      runHook postInstall
    '';
  };
in
stdenv.mkDerivation {
  pname = "scribe-desktop";
  version = "0.2.0";
  src = ../.;

  nativeBuildInputs = [ makeWrapper ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/share/scribe/ui" "$out/share/applications" "$out/share/icons/hicolor/scalable/apps"
    install -m 0755 "${scribeShell}/bin/scribe-shell" "$out/bin/.scribe-shell-unwrapped"
    ln -s "${leanui-webview-host}/bin/leanui-webview-host" "$out/bin/leanui-webview-host"
    cp -r desktop/ui/dist/* "$out/share/scribe/ui/"
    cp assets/scribe.desktop "$out/share/applications/scribe.desktop"
    cp assets/scribe.svg "$out/share/icons/hicolor/scalable/apps/scribe.svg"

    makeWrapper "$out/bin/.scribe-shell-unwrapped" "$out/bin/scribe-shell" \
      --set LEANUI_WEBVIEW_HOST "${leanui-webview-host}/bin/leanui-webview-host" \
      --set-default LEANUI_WEBVIEW_INIT_JS "window.__SCRIBE_NATIVE_SHELL__=true;document.documentElement.dataset.nativeShell='true';" \
      --set-default SCRIBE_UI_DIST "$out/share/scribe/ui" \
      --set-default SCRIBE_LOCALD_BIN "${scribe-locald}/bin/scribe-locald" \
      --prefix GIO_EXTRA_MODULES : "${glib-networking}/lib/gio/modules" \
      --prefix PATH : "${lib.makeBinPath [ curl python3 ]}" \
      --suffix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ vulkan-loader ]}:/run/opengl-driver/lib"

    install -m 0644 nix/launch-ui.py "$out/share/scribe/launch-ui.py"
    ln -s "${scribe-locald}/${python3.sitePackages}/scribe_daemon" "$out/share/scribe/scribe_daemon"
    cat > "$out/bin/scribe" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
export SCRIBE_UI_DIST="''${SCRIBE_UI_DIST:-@out@/share/scribe/ui}"
export SCRIBE_PORT="''${SCRIBE_PORT:-47921}"
# An explicit UI URL (development or remote UI) bypasses package matching.
export SCRIBE_LOCALD_BIN="''${SCRIBE_LOCALD_BIN:-@locald@/bin/scribe-locald}"

if [ "''${1:-}" = "--self-test" ]; then
  LEANUI_WEBVIEW_BACKEND=software "@out@/bin/scribe-shell" --self-test
  "@locald@/bin/scribe-locald" --self-test
  exit 0
fi

# Headless golden renders spawn their own ephemeral isolated scribe-locald + sample vault
for arg in "$@"; do
  if [ "$arg" = "--headless-golden" ]; then
    exec "@out@/bin/scribe-shell" "$@"
  fi
done

if ! (exec 3<>"/dev/tcp/127.0.0.1/''${SCRIBE_PORT}") 2>/dev/null; then
  "@locald@/bin/scribe-locald" >/dev/null 2>&1 &
  DAEMON_PID=$!
  trap 'kill "$DAEMON_PID" 2>/dev/null || true' EXIT
  for _ in $(seq 1 40); do
    if (exec 3<>"/dev/tcp/127.0.0.1/''${SCRIBE_PORT}") 2>/dev/null; then
      exec 3>&-
      break
    fi
    sleep 0.1
  done
else
  exec 3>&-
  if [ -z "''${SCRIBE_UI_URL:-}" ]; then
    exec "${python3}/bin/python3" -I "@out@/share/scribe/launch-ui.py" "@out@/bin/scribe-shell" "$@"
  fi
fi

exec "@out@/bin/scribe-shell" "$@"
EOF
    substituteInPlace "$out/bin/scribe" \
      --replace-fail "@out@" "$out" \
      --replace-fail "@locald@" "${scribe-locald}"
    chmod +x "$out/bin/scribe"
    runHook postInstall
  '';

  passthru = {
    inherit scribe-locald scribeShell leanui-webview-host;
  };

  meta = with lib; {
    description = "Scribe Desktop — Zero-GTK LeanUI.Kit + WPE DMA-BUF Markdown, LaTeX, and Voice Notes";
    license = licenses.mit;
    platforms = platforms.linux;
    mainProgram = "scribe";
  };
}
