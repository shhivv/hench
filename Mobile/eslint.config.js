// https://docs.expo.dev/guides/using-eslint/
const { defineConfig } = require('eslint/config');
const expoConfig = require('eslint-config-expo/flat');

module.exports = defineConfig([
  expoConfig,
  {
    ignores: ['dist/*', '.expo/*'],
  },
  {
    // Config plugins run in Node while the native project is generated, not in the app.
    files: ['plugins/**/*.js'],
    languageOptions: { globals: { __dirname: 'readonly' } },
  },
]);
