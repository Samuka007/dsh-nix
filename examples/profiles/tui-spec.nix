{ profilesLib, inBoxNames }:
profilesLib.mkProfileBundle {
  name = "tui-spec";
  inherit inBoxNames;
  plugins = [
    ("file:" + toString ./../plugins/tui-core)
  ];
  specsHash = "sha256-9rDj415BHSZukEiZ6vlE3e2EgypT1JvlrJ4Ag6djlqU=";
}
