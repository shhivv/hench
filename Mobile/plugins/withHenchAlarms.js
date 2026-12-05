// The widget extension (HenchAlarms), with Live Activities turned on for the app. It shows two Live Activities:
// - timers and alarms from Hench (docs/hench-device.md): the countdown AlarmKit shows, on the Lock Screen and in the
//   Dynamic Island. AlarmKit is iOS 26: the extension runs on iOS 17 like the app (an extension can't need a newer iOS
//   than its app), shows no countdown before 26, and links AlarmKit weakly;
// - work on the Mac (docs/hench-cloud.md, "Live Activity"): what they asked, the step Hench is on, and Allow and Don't
//   Allow for an approval. Its attributes and the intent those buttons run are in the app too (a Live Activity's
//   intents run in the app), so they're added to both.
const fs = require('fs');
const path = require('path');
const { IOSConfig, withDangerousMod, withInfoPlist, withXcodeProject } = require('expo/config-plugins');

const { APP_GROUP_DEFAULTS, addExtensionTarget, extensionInfoPlist, writeExtensionFolder } = require('./extensionTarget');

const NAME = 'HenchAlarms';
const LIVE = path.join(__dirname, 'hench-live');
/** In the app as well as the extension. */
const SHARED_WITH_APP = [path.join(LIVE, 'HenchWorkAttributes.swift'), path.join(LIVE, 'AnswerHenchIntent.swift')];
const SOURCES = [
  path.join(__dirname, 'hench-alarms', 'AlarmCountdown.swift'),
  path.join(LIVE, 'WorkActivity.swift'),
  path.join(LIVE, 'HenchMark.swift'),
  ...SHARED_WITH_APP,
];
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
      const root = modConfig.modRequest.platformProjectRoot;
      writeExtensionFolder(root, {
        name: NAME,
        sources: SOURCES,
        infoPlist: extensionInfoPlist(modConfig, { NSExtensionPointIdentifier: 'com.apple.widgetkit-extension' }),
        // Answering from the Live Activity (AnswerHenchIntent) reads which Mac it is from the app group.
        privacy: [APP_GROUP_DEFAULTS],
      });
      const appFolder = path.join(root, modConfig.modRequest.projectName);
      for (const source of SHARED_WITH_APP) fs.copyFileSync(source, path.join(appFolder, path.basename(source)));
      return modConfig;
    },
  ]);

  config = withXcodeProject(config, (modConfig) => {
    const project = modConfig.modResults;
    const projectName = modConfig.modRequest.projectName;
    addExtensionTarget(project, {
      name: NAME,
      sources: SOURCES,
      bundleId,
      team: ios.appleTeamId,
      deploymentTarget: DEPLOYMENT_TARGET,
      settings: { OTHER_LDFLAGS: '"$(inherited) -weak_framework AlarmKit"' },
    });
    for (const source of SHARED_WITH_APP) {
      const filepath = `${projectName}/${path.basename(source)}`;
      if (!project.hasFile(filepath)) {
        IOSConfig.XcodeUtils.addBuildSourceFileToGroup({ filepath, groupName: projectName, project });
      }
    }
    return modConfig;
  });
  return config;
}

module.exports = withHenchAlarms;
