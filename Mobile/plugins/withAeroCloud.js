// Aero Cloud's native setup that app.json can't say on its own (docs/aero-cloud.md): the notification service
// extension that puts the real words into a notification from Aero. It gets the app's iCloud entitlements (it fetches
// and decrypts the `Alert` from the person's private database), and is embedded in the app.
const fs = require('fs');
const path = require('path');
const { withDangerousMod, withXcodeProject } = require('expo/config-plugins');

const NAME = 'AeroNotifications';
const SOURCE = path.join(__dirname, 'aero-notifications', 'NotificationService.swift');
const INFO_PLIST = `${NAME}-Info.plist`;
const ENTITLEMENTS = `${NAME}.entitlements`;
const DEPLOYMENT_TARGET = '17.0';
/** The app's entitlements the extension needs too. */
const CLOUD_KEYS = [
  'com.apple.developer.icloud-container-identifiers',
  'com.apple.developer.icloud-services',
  'com.apple.developer.icloud-container-environment',
];

function withAeroCloud(config) {
  const ios = config.ios ?? {};
  if (!ios.bundleIdentifier) throw new Error('withAeroCloud: ios.bundleIdentifier is required');
  const bundleId = `${ios.bundleIdentifier}.notifications`;
  const entitlements = {};
  for (const key of CLOUD_KEYS) {
    if (ios.entitlements?.[key] === undefined) throw new Error(`withAeroCloud: ios.entitlements needs ${key}`);
    entitlements[key] = ios.entitlements[key];
  }

  config = withDangerousMod(config, [
    'ios',
    async (modConfig) => {
      const dir = path.join(modConfig.modRequest.platformProjectRoot, NAME);
      fs.mkdirSync(dir, { recursive: true });
      fs.copyFileSync(SOURCE, path.join(dir, 'NotificationService.swift'));
      fs.writeFileSync(path.join(dir, INFO_PLIST), plist(infoPlist(modConfig)));
      fs.writeFileSync(path.join(dir, ENTITLEMENTS), plist(entitlements));
      return modConfig;
    },
  ]);

  config = withXcodeProject(config, (modConfig) => {
    addExtension(modConfig.modResults, { bundleId, team: ios.appleTeamId });
    return modConfig;
  });
  return config;
}

function infoPlist(config) {
  return {
    CFBundleDevelopmentRegion: '$(DEVELOPMENT_LANGUAGE)',
    CFBundleDisplayName: 'Aero',
    CFBundleExecutable: '$(EXECUTABLE_NAME)',
    CFBundleIdentifier: '$(PRODUCT_BUNDLE_IDENTIFIER)',
    CFBundleInfoDictionaryVersion: '6.0',
    CFBundleName: '$(PRODUCT_NAME)',
    CFBundlePackageType: 'XPC!',
    // The same as the app's, as App Store Connect requires.
    CFBundleShortVersionString: config.version ?? '1.0.0',
    CFBundleVersion: config.ios?.buildNumber ?? '1',
    NSExtension: {
      NSExtensionPointIdentifier: 'com.apple.usernotifications.service',
      NSExtensionPrincipalClass: '$(PRODUCT_MODULE_NAME).NotificationService',
    },
  };
}

/** Adds the extension's target (once): its files, build phases and settings, and its embedding in the app. */
function addExtension(project, { bundleId, team }) {
  if (project.pbxTargetByName(NAME)) return;
  const objects = project.hash.project.objects;
  // `addTarget` expects these sections, which a project with one target doesn't have.
  objects.PBXTargetDependency = objects.PBXTargetDependency || {};
  objects.PBXContainerItemProxy = objects.PBXContainerItemProxy || {};

  const group = project.addPbxGroup(['NotificationService.swift', INFO_PLIST, ENTITLEMENTS], NAME, NAME);
  project.addToPbxGroup(group.uuid, project.getFirstProject().firstProject.mainGroup);

  // An app extension: embedded in the app's PlugIns, and built before it.
  const target = project.addTarget(NAME, 'app_extension', NAME, bundleId);
  project.addBuildPhase(['NotificationService.swift'], 'PBXSourcesBuildPhase', 'Sources', target.uuid);
  project.addBuildPhase([], 'PBXResourcesBuildPhase', 'Resources', target.uuid);
  project.addBuildPhase([], 'PBXFrameworksBuildPhase', 'Frameworks', target.uuid);

  const configurations = project.pbxXCBuildConfigurationSection();
  for (const key of Object.keys(configurations)) {
    const settings = configurations[key].buildSettings;
    if (!settings || settings.PRODUCT_NAME !== `"${NAME}"`) continue;
    Object.assign(settings, {
      CODE_SIGN_ENTITLEMENTS: `${NAME}/${ENTITLEMENTS}`,
      CODE_SIGN_STYLE: 'Automatic',
      INFOPLIST_FILE: `${NAME}/${INFO_PLIST}`,
      GENERATE_INFOPLIST_FILE: 'NO',
      IPHONEOS_DEPLOYMENT_TARGET: DEPLOYMENT_TARGET,
      TARGETED_DEVICE_FAMILY: '1',
      SWIFT_VERSION: '5.0',
      CLANG_ENABLE_MODULES: 'YES',
      APPLICATION_EXTENSION_API_ONLY: 'YES',
      ...(team ? { DEVELOPMENT_TEAM: team } : {}),
    });
    if (settings.GCC_PREPROCESSOR_DEFINITIONS) settings.SWIFT_OPTIMIZATION_LEVEL = '"-Onone"';
  }
  if (team) project.addTargetAttribute('DevelopmentTeam', team, target);

  // The library leaves unset properties as `undefined`, which it writes out literally (an `explicitFileType` of
  // "undefined" would stop Xcode compiling the Swift file).
  const references = project.pbxFileReferenceSection();
  for (const key of Object.keys(references)) {
    const reference = references[key];
    if (!reference || typeof reference !== 'object') continue;
    for (const property of Object.keys(reference)) {
      if (reference[property] === undefined || reference[property] === 'undefined') delete reference[property];
    }
  }
}

/** A property list of strings, arrays and dictionaries. */
function plist(value) {
  const escape = (text) => String(text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  const write = (item, indent) => {
    const pad = '\t'.repeat(indent);
    if (Array.isArray(item)) {
      return `${pad}<array>\n${item.map((entry) => write(entry, indent + 1)).join('')}${pad}</array>\n`;
    }
    if (item && typeof item === 'object') {
      const entries = Object.entries(item)
        .map(([key, entry]) => `${pad}\t<key>${escape(key)}</key>\n${write(entry, indent + 1)}`)
        .join('');
      return `${pad}<dict>\n${entries}${pad}</dict>\n`;
    }
    if (typeof item === 'boolean') return `${pad}<${item}/>\n`;
    return `${pad}<string>${escape(item)}</string>\n`;
  };
  return (
    '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n' +
    `<plist version="1.0">\n${write(value, 0)}</plist>\n`
  );
}

module.exports = withAeroCloud;
