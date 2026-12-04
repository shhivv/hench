// Hench Cloud's native setup that app.json can't say on its own (docs/hench-cloud.md): the notification service
// extension that puts the real words into a notification from Hench. It gets the app's iCloud entitlements (it fetches
// and decrypts the `Alert` from the person's private database), and is embedded in the app.
const path = require('path');
const { withDangerousMod, withXcodeProject } = require('expo/config-plugins');

const { addExtensionTarget, extensionInfoPlist, writeExtensionFolder } = require('./extensionTarget');

const NAME = 'HenchNotifications';
const SOURCES = [path.join(__dirname, 'hench-notifications', 'NotificationService.swift')];
const DEPLOYMENT_TARGET = '17.0';
/** The app's entitlements the extension needs too. */
const CLOUD_KEYS = [
  'com.apple.developer.icloud-container-identifiers',
  'com.apple.developer.icloud-services',
  'com.apple.developer.icloud-container-environment',
];

function withHenchCloud(config) {
  const ios = config.ios ?? {};
  if (!ios.bundleIdentifier) throw new Error('withHenchCloud: ios.bundleIdentifier is required');
  const bundleId = `${ios.bundleIdentifier}.notifications`;
  const entitlements = {};
  for (const key of CLOUD_KEYS) {
    if (ios.entitlements?.[key] === undefined) throw new Error(`withHenchCloud: ios.entitlements needs ${key}`);
    entitlements[key] = ios.entitlements[key];
  }

  config = withDangerousMod(config, [
    'ios',
    async (modConfig) => {
      writeExtensionFolder(modConfig.modRequest.platformProjectRoot, {
        name: NAME,
        sources: SOURCES,
        infoPlist: extensionInfoPlist(modConfig, {
          NSExtensionPointIdentifier: 'com.apple.usernotifications.service',
          NSExtensionPrincipalClass: '$(PRODUCT_MODULE_NAME).NotificationService',
        }),
        entitlements,
      });
      return modConfig;
    },
  ]);

  config = withXcodeProject(config, (modConfig) => {
    addExtensionTarget(modConfig.modResults, {
      name: NAME,
      sources: SOURCES,
      bundleId,
      team: ios.appleTeamId,
      deploymentTarget: DEPLOYMENT_TARGET,
      entitlements,
    });
    return modConfig;
  });
  return config;
}

module.exports = withHenchCloud;
