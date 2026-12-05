// Adding an app extension to the generated project, for the config plugins that bring one (withHenchCloud,
// withHenchAlarms): its folder (Swift sources, Info.plist, entitlements), its target and settings, and its embedding in
// the app.
const fs = require('fs');
const path = require('path');

/**
 * Writes the extension's folder under the generated `ios/`: `sources` (absolute paths) copied in, and its Info.plist
 * and entitlements (when given) written out.
 */
function writeExtensionFolder(platformProjectRoot, { name, sources, infoPlist, entitlements }) {
  const dir = path.join(platformProjectRoot, name);
  fs.mkdirSync(dir, { recursive: true });
  for (const source of sources) fs.copyFileSync(source, path.join(dir, path.basename(source)));
  fs.writeFileSync(path.join(dir, `${name}-Info.plist`), plist(infoPlist));
  if (entitlements) fs.writeFileSync(path.join(dir, `${name}.entitlements`), plist(entitlements));
}

/**
 * Adds the extension's target (once): its files, build phases and settings (`settings`: any more), and its embedding in
 * the app.
 */
function addExtensionTarget(
  project,
  { name, sources, bundleId, team, deploymentTarget, entitlements, settings: more },
) {
  if (project.pbxTargetByName(name)) return;
  const objects = project.hash.project.objects;
  // `addTarget` expects these sections, which a project with one target doesn't have.
  objects.PBXTargetDependency = objects.PBXTargetDependency || {};
  objects.PBXContainerItemProxy = objects.PBXContainerItemProxy || {};

  const swiftFiles = sources.map((source) => path.basename(source));
  const infoPlist = `${name}-Info.plist`;
  const entitlementsFile = `${name}.entitlements`;
  const group = project.addPbxGroup(
    [...swiftFiles, infoPlist, ...(entitlements ? [entitlementsFile] : [])],
    name,
    name,
  );
  project.addToPbxGroup(group.uuid, project.getFirstProject().firstProject.mainGroup);

  // An app extension: embedded in the app's PlugIns, and built before it.
  const target = project.addTarget(name, 'app_extension', name, bundleId);
  project.addBuildPhase(swiftFiles, 'PBXSourcesBuildPhase', 'Sources', target.uuid);
  project.addBuildPhase([], 'PBXResourcesBuildPhase', 'Resources', target.uuid);
  project.addBuildPhase([], 'PBXFrameworksBuildPhase', 'Frameworks', target.uuid);

  const configurations = project.pbxXCBuildConfigurationSection();
  for (const key of Object.keys(configurations)) {
    const settings = configurations[key].buildSettings;
    if (!settings || settings.PRODUCT_NAME !== `"${name}"`) continue;
    Object.assign(settings, {
      ...(entitlements ? { CODE_SIGN_ENTITLEMENTS: `${name}/${entitlementsFile}` } : {}),
      CODE_SIGN_STYLE: 'Automatic',
      INFOPLIST_FILE: `${name}/${infoPlist}`,
      GENERATE_INFOPLIST_FILE: 'NO',
      IPHONEOS_DEPLOYMENT_TARGET: deploymentTarget,
      TARGETED_DEVICE_FAMILY: '1',
      SWIFT_VERSION: '5.0',
      CLANG_ENABLE_MODULES: 'YES',
      APPLICATION_EXTENSION_API_ONLY: 'YES',
      ...(team ? { DEVELOPMENT_TEAM: team } : {}),
      ...more,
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

/** An extension's Info.plist: the app's version (App Store Connect requires it), and its extension point. */
function extensionInfoPlist(config, extension) {
  return {
    CFBundleDevelopmentRegion: '$(DEVELOPMENT_LANGUAGE)',
    CFBundleDisplayName: 'Hench',
    CFBundleExecutable: '$(EXECUTABLE_NAME)',
    CFBundleIdentifier: '$(PRODUCT_BUNDLE_IDENTIFIER)',
    CFBundleInfoDictionaryVersion: '6.0',
    CFBundleName: '$(PRODUCT_NAME)',
    CFBundlePackageType: 'XPC!',
    CFBundleShortVersionString: config.version ?? '1.0.0',
    CFBundleVersion: config.ios?.buildNumber ?? '1',
    NSExtension: extension,
  };
}

/** A property list of strings, booleans, integers, arrays and dictionaries. */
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
    if (typeof item === 'number' && Number.isInteger(item)) return `${pad}<integer>${item}</integer>\n`;
    return `${pad}<string>${escape(item)}</string>\n`;
  };
  return (
    '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n' +
    `<plist version="1.0">\n${write(value, 0)}</plist>\n`
  );
}

module.exports = { addExtensionTarget, extensionInfoPlist, plist, writeExtensionFolder };
