# Builds the var/emoji/cache/<lock-hash>/... tree that bin/emoji/pipeline.py would otherwise fetch from unicode.org and the cldr-json release tag, keyed by sha256(sources.lock.yml)[:16] so cmd_build sees a cache hit instead of attempting network.
{
  lib,
  stdenvNoCC,
  python3,
  fetchurl,
  fetchFromGitHub,
  sourcesLockYml,
  locales,
}: let
  # Read the URL/sha256/ref directly out of sources.lock.yml so this derivation can't drift from what pipeline.py reads. pipeline.py points `url` at .../emoji/latest/emoji-test.txt and pins via sha256, so an Emoji-version bump is forced through an explicit hash change in the lock file rather than a silent content update.
  lockLines = lib.splitString "\n" (builtins.readFile sourcesLockYml);
  findField = key: let
    regex = ''^[[:space:]]+${key}:[[:space:]]*"([^"]+)".*'';
    matches = builtins.filter (m: m != null) (map (line: builtins.match regex line) lockLines);
  in
    if matches == []
    then throw "sources.lock.yml: missing field ${key}"
    else builtins.head (builtins.head matches);

  emojiTestUrl = findField "url";
  emojiTestSha256 = findField "sha256";
  cldrRef = findField "ref";

  emojiTestTxt = fetchurl {
    url = emojiTestUrl;
    sha256 = emojiTestSha256;
  };

  # Sparse-checkout the two annotation trees the pipeline reads; the full cldr-json tag is hundreds of MB and almost all of it is irrelevant here.
  cldrJson = fetchFromGitHub {
    owner = "unicode-org";
    repo = "cldr-json";
    rev = cldrRef;
    sha256 = "sha256-eLc/4TWCeq+qv+S3wzUDAyaYlx7Aith/pYPU0jPVH/I=";
    sparseCheckout = [
      "cldr-json/cldr-annotations-full/annotations"
      "cldr-json/cldr-annotations-derived-full/annotationsDerived"
    ];
  };

  builderScript = ''
    import hashlib
    import json
    import os
    import pathlib
    import shutil

    lock_path = pathlib.Path(os.environ["sourcesLockYml"])
    cldr_root = pathlib.Path(os.environ["cldrJson"])
    emoji_test = pathlib.Path(os.environ["emojiTestTxt"])
    out = pathlib.Path(os.environ["out"])
    locales = json.loads(os.environ["locales"])
    cldr_ref = os.environ["cldrRef"]

    lock_hash = hashlib.sha256(lock_path.read_bytes()).hexdigest()[:16]
    cache_root = out / lock_hash

    (cache_root / "unicode").mkdir(parents=True)
    shutil.copyfile(emoji_test, cache_root / "unicode" / "emoji-test.txt")

    ann_base = cldr_root / "cldr-json" / "cldr-annotations-full" / "annotations"
    der_base = cldr_root / "cldr-json" / "cldr-annotations-derived-full" / "annotationsDerived"

    # Mirrors pipeline.py's locale_candidates() so the fallback chain matches when CLDR doesn't ship the exact tag (e.g. "sr_Latn" → "sr-Latn" → "sr").
    def candidates(locale: str) -> list[str]:
        seen: list[str] = []
        for c in [locale, locale.replace("_", "-")]:
            if c not in seen:
                seen.append(c)
        if "_" in locale:
            base = locale.split("_", 1)[0]
            if base not in seen:
                seen.append(base)
        return seen

    annotations_tpl = (
        f"https://raw.githubusercontent.com/unicode-org/cldr-json/{cldr_ref}"
        "/cldr-json/cldr-annotations-full/annotations/{locale}/annotations.json"
    )
    derived_tpl = (
        f"https://raw.githubusercontent.com/unicode-org/cldr-json/{cldr_ref}"
        "/cldr-json/cldr-annotations-derived-full/annotationsDerived/{locale}/annotations.json"
    )

    for locale in locales:
        target_dir = cache_root / "cldr" / locale
        target_dir.mkdir(parents=True)
        picked = None
        for c in candidates(locale):
            ann = ann_base / c / "annotations.json"
            der = der_base / c / "annotations.json"
            if ann.exists() and der.exists():
                shutil.copyfile(ann, target_dir / "annotations.json")
                shutil.copyfile(der, target_dir / "annotationsDerived.json")
                picked = c
                break
        if picked is None:
            # Locales with no CLDR annotations published (eo, ie at the 48.2.0 tag) get pipeline.py's not_found shape: empty stub JSON for both files plus a marker meta.json, since the cache-hit detector requires all three to exist.
            (target_dir / "annotations.json").write_text("{}\n")
            (target_dir / "annotationsDerived.json").write_text("{}\n")
            meta = {
                "locale": locale,
                "source_locale": None,
                "status": "not_found",
                "details": [f"{locale}: annotations not found (404)"],
            }
        else:
            meta = {
                "locale": locale,
                "source_locale": picked,
                "annotations_url": annotations_tpl.format(locale=picked),
                "derived_url": derived_tpl.format(locale=picked),
            }
        (target_dir / "meta.json").write_text(json.dumps(meta, indent=2))
  '';
in
  stdenvNoCC.mkDerivation {
    pname = "komai-emoji-cache";
    version = cldrRef;

    dontUnpack = true;
    nativeBuildInputs = [python3];

    inherit sourcesLockYml cldrJson cldrRef emojiTestTxt;
    locales = builtins.toJSON locales;

    buildPhase = ''
      runHook preBuild
      python3 -c ${lib.escapeShellArg builderScript}
      runHook postBuild
    '';

    installPhase = "true";
  }
