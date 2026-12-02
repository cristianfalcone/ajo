# Third-party notices

Ajo-authored code is licensed under ISC in `LICENSE`. Linked third-party code
retains its independent licenses below; the complete binary is not solely ISC.
The source inputs are pinned in `scripts/builder.lock` and vendor provenance.

| Component | License | Notice |
|---|---|---|
| QuickJS-NG 0.16.1 | MIT | `licenses/quickjs-MIT.txt` |
| Unicode tables in QuickJS | Unicode-3.0 | `licenses/quickjs-Unicode-3.0.txt` |
| musl 1.2.6-r2 | MIT and preserved source notices | `licenses/musl-linked-notices.txt` |
| GCC 15.2.0-r5 startup/runtime support | GPL-3.0-or-later WITH GCC-exception-3.1 | `licenses/gcc-COPYING3`, `licenses/gcc-COPYING.RUNTIME` |

GCC startup/runtime code retains its own license and Runtime Library Exception.
The GCC/standard GNU LTO compilation used here is an eligible compilation
process: the exception permits the executable combination under the independent
modules' terms. This does not relicense the Ajo source under GPL. No GCC static
archive, compiler program, sanitizer runtime or libstdc++ is included.

The musl notice file includes upstream's whole-library COPYRIGHT followed by
notices from the union of sources linked into the pair. Descriptions of other
architectures in that upstream text do not imply those architectures are shipped.
