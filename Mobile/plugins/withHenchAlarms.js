// Timers and alarms from Hench (docs/hench-device.md): the widget extension with the Live Activity AlarmKit shows while a
// timer counts down (on the Lock Screen and in the Dynamic Island), and Live Activities turned on for the app. AlarmKit
// is iOS 26: the extension runs on iOS 17 like the app (an extension can't need a newer iOS than its app), shows
// nothing before 26, and links AlarmKit weakly.
const path = require('path');
const { withDangerousMod, withInfoPlist, withXcodeProject } = require('expo/config-plugins');

const { addExtensionTarget, extensionInfoPlist, writeExtensionFolder } = require('./extensionTarget');

const NAME = 'HenchAlarms';
const SOURCES = [path.join(__dirname, 'hench-alarms', 'AlarmCountdown.swift')];
const DEPLOYMENT_TARGET = '17.0';

function withHenchAlarms(config) {
  const ios = config.ios ?? {};
  if (!ios.bundleIdentifier) throw new Error('withHenchAlarms: ios.bundleIdentifier is required');
  const bundleId = `${ios.bundleIdentifier}.alarms`;

  config = withInfoPlist(config, (modConfig) => {
    modConfig.modResults.NSSupportsLiveActivities = true;
    return modConfig;
  });

  config = withDangerousMod(config, [
    'ios',
    async (modConfig) => {
      writeExtensionFolder(modConfig.modRequest.platformProjectRoot, {
        name: NAME,
        sources: SOURCES,
        infoPlist: extensionInfoPlist(modConfig, { NSExtensionPointIdentifier: 'com.apple.widgetkit-extension' }),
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
      settings: { OTHER_LDFLAGS: '"$(inherited) -weak_framework AlarmKit"' },
    });
    return modConfig;
  });
  return config;
}

module.exports = withHenchAlarms;
