// Learn more: https://docs.expo.dev/guides/customizing-metro
const { getDefaultConfig } = require('expo/metro-config');

const config = getDefaultConfig(__dirname);

// The mock Mac rewrites its state as it runs; keep Metro from watching it, or every change flashes "Refreshing…".
config.resolver.blockList = [...config.resolver.blockList, /[\\/]tools[\\/]\.mock-mac[\\/].*/];

module.exports = config;
