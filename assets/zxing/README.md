# ZXing-WASM browser reader

Vendored, unmodified reader-only IIFE and WASM from npm package `zxing-wasm@3.1.9`
(MIT; ZXing-C++ and C++ bindings Apache-2.0).

Source: https://registry.npmjs.org/zxing-wasm/-/zxing-wasm-3.1.9.tgz
Source paths: `package/dist/iife/reader/index.js` and
`package/dist/reader/zxing_reader.wasm`.
ZXing-C++ commit: `16f1d281f280700abb73ea14b16f6af197a98a09`.

SHA-256:
- JS: `456a27a109cfc6019695f19de634e8aac9e92b0b984757036de467a3c4f31057`
- WASM: `98354cd653ca45dd875673c34ab4b0e995672f3eda758d6ab79a1ed8b77811f1`

Only the reader is shipped. Flutter loads these local web assets and passes
the WASM bytes explicitly, overriding the library's default CDN path.
