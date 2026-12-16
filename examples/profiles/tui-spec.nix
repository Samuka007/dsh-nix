{ profilesLib, inBoxNames }:
profilesLib.mkProfileBundle {
  name = "tui-spec";
  inherit inBoxNames;
  plugins = [
    ("file:" + toString ./../plugins/tui-core)
  ];
  specsHash = "sha256-3CHip5m4kEpUeS8vsbkhGHjsfAaIS/04dolm71lG/EU=";
}
