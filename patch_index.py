#!/usr/bin/env python3
"""Inject an Array/TypedArray.prototype.at() polyfill into the downloaded web bundle.

The upstream WordCraft web bundle uses wasm-bindgen's `__wbg_at` helper, which calls
`arg0.at(arg1)`.  `Array.prototype.at` only exists in Safari/iPadOS 15.4+, so on
iPadOS 15.1 the WASM loads fine but startup throws a TypeError and the app stays
blank.  This script is intentionally generic: the upstream bundle is downloaded
fresh by CI and its hashed filenames change between releases.
"""
from pathlib import Path
import sys

MARKER = "/* wc-at-polyfill */"
POLY = """<script>/* wc-at-polyfill */
(function () {
  function at(n) {
    n = Number(n);
    if (!isFinite(n)) n = 0;
    n = Math.trunc(n);
    var len = this.length;
    if (n < 0) n += len;
    return (n < 0 || n >= len) ? undefined : this[n];
  }
  if (typeof Array.prototype.at !== 'function') {
    Object.defineProperty(Array.prototype, 'at', { value: at, writable: true, configurable: true });
  }
  if (typeof String.prototype.at !== 'function') {
    Object.defineProperty(String.prototype, 'at', { value: at, writable: true, configurable: true });
  }
  var names = ['Int8Array', 'Uint8Array', 'Uint8ClampedArray', 'Int16Array', 'Uint16Array',
               'Int32Array', 'Uint32Array', 'Float32Array', 'Float64Array',
               'BigInt64Array', 'BigUint64Array'];
  for (var i = 0; i < names.length; i++) {
    var C = window[names[i]];
    if (C && typeof C.prototype.at !== 'function') {
      Object.defineProperty(C.prototype, 'at', { value: at, writable: true, configurable: true });
    }
  }
})();
</script>
"""

path = Path("web/index.html")
if not path.exists():
    sys.exit("web/index.html not found")
html = path.read_text(encoding="utf-8")
if MARKER in html:
    print("polyfill already present")
    sys.exit(0)
needle = '<script type="module">'
if needle not in html:
    sys.exit("could not find module script tag in web/index.html")
html = html.replace(needle, POLY + needle, 1)
path.write_text(html, encoding="utf-8")
print("injected at() polyfill into", path)
