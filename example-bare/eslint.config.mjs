import { fixupConfigRules } from '@eslint/compat';
import { FlatCompat } from '@eslint/eslintrc';
import js from '@eslint/js';
import { defineConfig } from 'eslint/config';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const compat = new FlatCompat({
  baseDirectory: __dirname,
  recommendedConfig: js.configs.recommended,
  allConfig: js.configs.all,
});

// ESLint 10 has no eslintrc loader. @react-native/eslint-config's flat export
// still pulls ESLint 8-era plugins, so load the legacy config through FlatCompat,
// matching the library root.
export default defineConfig([
  {
    extends: fixupConfigRules(compat.extends('@react-native')),
  },
]);
