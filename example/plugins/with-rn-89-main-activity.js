// Expo SDK 58's bare template still targets the previous React Native template.
// 0.89 removed DefaultNewArchitectureEntryPoint.fabricEnabled, and the
// sourceURL(for:) bridge override no longer exists. Prebuild regenerates both
// files, so strip those references here.
const { withAppDelegate, withMainActivity } = require('expo/config-plugins');

function stripFabricEnabled(contents) {
  return contents
    .replace(
      /\nimport com\.facebook\.react\.defaults\.DefaultNewArchitectureEntryPoint\.fabricEnabled/,
      ''
    )
    .replace(/,\s*fabricEnabled(?=\s*\))/, '');
}

function stripSourceURLOverride(contents) {
  return contents.replace(
    /\n {2}override func sourceURL\(for bridge: RCTBridge\) -> URL\? \{[\s\S]*?\n {2}\}\n/,
    '\n'
  );
}

function withRn89MainActivity(config) {
  config = withMainActivity(config, (mod) => {
    mod.modResults.contents = stripFabricEnabled(mod.modResults.contents);
    return mod;
  });
  return withAppDelegate(config, (mod) => {
    mod.modResults.contents = stripSourceURLOverride(mod.modResults.contents);
    return mod;
  });
}

module.exports = withRn89MainActivity;
module.exports.stripFabricEnabled = stripFabricEnabled;
module.exports.stripSourceURLOverride = stripSourceURLOverride;
