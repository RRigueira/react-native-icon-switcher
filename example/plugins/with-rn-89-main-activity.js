// Expo SDK 58's bare template still imports
// DefaultNewArchitectureEntryPoint.fabricEnabled. React Native 0.89 removed
// that property; the two-argument DefaultReactActivityDelegate is the template
// constructor. Prebuild regenerates MainActivity.kt, so strip the reference here.
const { withMainActivity } = require('expo/config-plugins');

function stripFabricEnabled(contents) {
  return contents
    .replace(
      /\nimport com\.facebook\.react\.defaults\.DefaultNewArchitectureEntryPoint\.fabricEnabled/,
      ''
    )
    .replace(/,\s*fabricEnabled(?=\s*\))/, '');
}

function withRn89MainActivity(config) {
  return withMainActivity(config, (config) => {
    config.modResults.contents = stripFabricEnabled(config.modResults.contents);
    return config;
  });
}

module.exports = withRn89MainActivity;
module.exports.stripFabricEnabled = stripFabricEnabled;
