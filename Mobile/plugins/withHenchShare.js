// Sharing to Hench from any app (docs/hench-cloud.md, "Sharing to Hench"): the share extension, and the app group the
// app and it share (the Mac to send to, and shares waiting for the app). It gets the app's iCloud entitlements, to send
// what's shared as commands straight to the Mac, and is embedded in the app.
const path = require('path');
const { withDangerousMod, withXcodeProject } = require('expo/config-plugins');

const { APP_GROUP_DEFAULTS, addExtensionTarget, extensionInfoPlist, writeExtensionFolder } = require('./extensionTarget');

const NAME = 'HenchShare';
const SOURCES = [path.join(__dirname, 'hench-share', 'ShareViewController.swift')];
const DEPLOYMENT_TARGET = '17.0';
/** The app's entitlements the extension needs too. */
const SHARED_KEYS = [
  'com.apple.developer.icloud-container-identifiers',
  'com.apple.developer.icloud-services',
  'com.apple.developer.icloud-container-environment',
  'com.apple.security.application-groups',
];

function withHenchShare(config) {
  const ios = config.ios ?? {};
  if (!ios.bundleIdentifier) throw new Error('withHenchShare: ios.bundleIdentifier is required');
  const bundleId = `${ios.bundleIdentifier}.share`;
  const entitlements = {};
  for (const key of SHARED_KEYS) {
    if (ios.entitlements?.[key] === undefined) throw new Error(`withHenchShare: ios.entitlements needs ${key}`);
    entitlements[key] = ios.entitlements[key];
  }

  config = withDangerousMod(config, [
    'ios',
    async (modConfig) => {
      writeExtensionFolder(modConfig.modRequest.platformProjectRoot, {
        name: NAME,
        sources: SOURCES,
        infoPlist: extensionInfoPlist(modConfig, {
          NSExtensionPointIdentifier: 'com.apple.share-services',
          NSExtensionPrincipalClass: '$(PRODUCT_MODULE_NAME).ShareViewController',
          NSExtensionAttributes: {
            // Links, text and up to 10 photos: what Hench can take in a message.
            NSExtensionActivationRule: {
              NSExtensionActivationSupportsWebURLWithMaxCount: 1,
              NSExtensionActivationSupportsWebPageWithMaxCount: 1,
              NSExtensionActivationSupportsText: true,
              NSExtensionActivationSupportsImageWithMaxCount: 10,
            },
          },
        }),
        entitlements,
        // It reads which Mac to send to from the app group.
        privacy: [APP_GROUP_DEFAULTS],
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

module.exports = withHenchShare;
