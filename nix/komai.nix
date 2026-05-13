{
  lib,
  callPackage,
  stdenv,
  cmake,
  ninja,
  pkg-config,
  python3,
  git,
  fetchFromGitHub,
  fetchCrate,
  rustPlatform,
  rustToolchain,
  qt6,
  qt6Packages,
  kdsingleapplication,
  litehtml,
  gumbo,
}: let
  # CPM in CMakeLists pins Corrosion at v0.6.1 and fetches from GitHub at configure time; pre-fetch the same tag and pass via CPM_Corrosion_SOURCE so the sandbox doesn't need network.
  corrosionSrc = fetchFromGitHub {
    owner = "corrosion-rs";
    repo = "corrosion";
    rev = "v0.6.1";
    sha256 = "sha256-ppuDNObfKhneD9AlnPAvyCRHKW3BidXKglD1j/LE9CM=";
  };

  cargoVendor = rustPlatform.importCargoLock {
    lockFile = ../src/rust/Cargo.lock;
  };

  # Corrosion's corrosion_add_cxxbridge runs `cargo install cxxbridge-cmd` at configure time if find_program(cxxbridge) fails; putting the right version on PATH (via nativeBuildInputs below) makes the check pass and skips the install rule entirely.
  cxxbridgeVersion = "1.0.194";
  cxxbridge = rustPlatform.buildRustPackage rec {
    pname = "cxxbridge-cmd";
    version = cxxbridgeVersion;
    src = fetchCrate {
      inherit pname version;
      hash = "sha256-yrB/kKY1qWjWa4c3tOLKb+w00BnvM6cegAhjq8uhK6c=";
    };
    cargoHash = "sha256-Pxq7SSOjk3xPVytIUnwJTci/PXnD8EPxCelItvJDKr8=";
    doCheck = false;
  };

  version = lib.strings.removeSuffix "\n" (builtins.readFile ../VERSION.txt);

  komaiLocales = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../resources/langs)
  );

  emojiCache = callPackage ./emoji-cache.nix {
    sourcesLockYml = ../bin/emoji/sources.lock.yml;
    locales = komaiLocales;
  };
in
  stdenv.mkDerivation {
    pname = "komai";
    inherit version;

    src = ../.;

    nativeBuildInputs = [
      cmake
      ninja
      pkg-config
      python3
      git
      rustToolchain
      rustPlatform.cargoSetupHook
      qt6.wrapQtAppsHook
      cxxbridge
    ];

    buildInputs = [
      qt6.qtbase
      qt6.qtdeclarative
      qt6.qtmultimedia
      qt6.qtsvg
      qt6.qttools
      qt6.qtimageformats
      qt6Packages.qtkeychain
      kdsingleapplication
      litehtml
      # nixpkgs' litehtml declares gumbo via INTERFACE_LINK_LIBRARIES but does not propagate the package; consumers have to bring it.
      gumbo
    ];

    cargoRoot = "src/rust";
    cargoDeps = cargoVendor;

    cmakeFlags = [
      (lib.cmakeBool "CPM_USE_LOCAL_PACKAGES" true)
      (lib.cmakeBool "VOIP" false)
      (lib.cmakeFeature "CPM_Corrosion_SOURCE" "${corrosionSrc}")
      # Skip macdeployqt's internal strip + codesign on Nix.
      # nixpkgs' cctools strip rejects LC_DYLD_CHAINED_FIXUPS and macdeployqt's spawned codesign fails silently inside the sandbox.
      # The postInstall below signs the bundle explicitly; neither failure is fatal but together they produce a wall of ERROR noise.
      (lib.cmakeFeature "KOMAI_DEPLOY_TOOL_OPTIONS" "-no-strip;-no-codesign")
    ];

    # Stage the FOD emoji cache into the tree where pipeline.py looks; emoji-cache.nix computes the same sha256(sources.lock.yml)[:16] as the pipeline so the directory name matches.
    postUnpack = ''
      mkdir -p $sourceRoot/var/emoji/cache
      cp -r ${emojiCache}/. $sourceRoot/var/emoji/cache/
      chmod -R u+w $sourceRoot/var/emoji
    '';

    # Hard-fail on any surprise crates.io fetch instead of letting one slip through with no signal.
    CARGO_NET_OFFLINE = "true";

    # nixpkgs splits Qt into per-module store paths, so komai_logo_asset_generator (a Qt helper compiled and run during this build) can't find the qicns image-format plugin from qtimageformats by default — needed to write the macOS bundle icon.
    # wrapQtAppsHook only patches binaries at install time, which doesn't help mid-build.
    QT_PLUGIN_PATH = "${qt6.qtimageformats}/lib/qt-6/plugins";

    # qt_generate_deploy_qml_app_script (cmake --install on Darwin) already stages every Qt framework into the bundle.
    # wrapQtAppsHook then "wraps" each framework binary by replacing the Mach-O with a shell wrapper, which dyld rejects ("cannot link against a main executable").
    dontWrapQtApps = stdenv.hostPlatform.isDarwin;

    # macdeployqt only walks the plugin dir of the qtbase it ships with, so on split-output nixpkgs Qt6 it never sees libqsvg / libqsvgicon — both live in qtsvg's plugins dir.
    # Without them QPixmap("…svg") returns null and ColorImageProvider segfaults; copy them in and rewrite their install names to match what macdeployqt did to the rest.
    # macdeployqt is invoked with -no-codesign (see CMakeLists.txt), so this codesign owns signing the whole bundle. Without a signature, macOS's Security daemon stalls keychain requests indefinitely for /nix/store-launched apps.
    postInstall = lib.optionalString stdenv.hostPlatform.isDarwin ''
      plugins=$out/komai.app/Contents/PlugIns
      qtbase=${qt6.qtbase.out}
      qtsvg=${qt6.qtsvg}

      install -Dm755 $qtsvg/lib/qt-6/plugins/imageformats/libqsvg.dylib \
          $plugins/imageformats/libqsvg.dylib
      install -Dm755 $qtsvg/lib/qt-6/plugins/iconengines/libqsvgicon.dylib \
          $plugins/iconengines/libqsvgicon.dylib

      for plugin in $plugins/imageformats/libqsvg.dylib $plugins/iconengines/libqsvgicon.dylib; do
          install_name_tool \
              -change $qtsvg/lib/QtSvg.framework/Versions/A/QtSvg \
                      @loader_path/../../Frameworks/QtSvg.framework/Versions/A/QtSvg \
              -change $qtbase/lib/QtGui.framework/Versions/A/QtGui \
                      @loader_path/../../Frameworks/QtGui.framework/Versions/A/QtGui \
              -change $qtbase/lib/QtCore.framework/Versions/A/QtCore \
                      @loader_path/../../Frameworks/QtCore.framework/Versions/A/QtCore \
              $plugin
      done

      /usr/bin/codesign --force --deep --sign - "$out/komai.app"
    '';

    meta = with lib; {
      description = "A Matrix chat app you can get to love";
      homepage = "https://github.com/etkecc/komai";
      license = licenses.gpl3Plus;
      platforms = platforms.darwin;
      mainProgram = "komai";
    };
  }
