import js from '@eslint/js'
import { defineConfig, globalIgnores } from 'eslint/config'
import tseslint from 'typescript-eslint'

// Not type-aware: fast, and needs no tsconfig project. `pnpm lint` never fixes, so the fork in src/upstream stays
// byte-identical to the Mac's v2.0.1 sources (prettier skips it too).
export default defineConfig([
  globalIgnores(['build/', 'node_modules/']),
  js.configs.recommended,
  tseslint.configs.recommended,
  {
    files: ['src/upstream/**'],
    rules: {
      // desktopInput.ts JOINER tests one code point against ZWJ, VS15, VS16 and marks on purpose.
      'no-misleading-character-class': 'off',
    },
  },
])
