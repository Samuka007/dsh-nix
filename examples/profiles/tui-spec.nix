{ profilesLib, inBoxNames }:
profilesLib.mkProfileBundle {
  name = "tui-spec";
  inherit inBoxNames;
  plugins = [
    ("file:" + toString ./../plugins/tui-core)
  ];
  specsHash = "sha256-N9i7+/eBeOcUf3VuXBS+/J9f5vQO0UWa/BgBnVFfArQ=";
}
