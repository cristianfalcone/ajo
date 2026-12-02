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
| SQLite 3.53.4-r0 core | Public domain | `licenses/sqlite-blessing.txt` |
| TweetNaCl 20140427 | Public domain | `licenses/tweetnacl-public-domain.txt` |
| Argon2 20190702-r5 | CC0-1.0 (selected option) | `licenses/argon2-CC0-1.0.txt` |
| Mbed TLS 4.1.1-r0 and TF-PSA-Crypto 1.1.1 | Apache-2.0 (selected option) | `licenses/mbedtls-Apache-2.0.txt` |
| GCC auxiliary arithmetic header | LGPL-2.1-or-later with unrestricted compiled-link permission | `licenses/gcc-longlong-notice.txt` |

GCC startup/runtime code retains its own license and Runtime Library Exception.
The GCC/standard GNU LTO compilation used here is an eligible compilation
process: the exception permits the executable combination under the independent
modules' terms. This does not relicense the Ajo source under GPL. No GCC static
archive, compiler program, sanitizer runtime or libstdc++ is included.

The musl notice file includes upstream's whole-library COPYRIGHT followed by
notices from the union of sources linked into the pair. Descriptions of other
architectures in that upstream text do not imply those architectures are shipped.

The runtime also links the components listed after GCC above. Mbed TLS and
TF-PSA-Crypto use their Apache-2.0 option; the exact release has no NOTICE file.
Alpine's package configures pthread support and defines PATH_MAX in
TF-PSA-Crypto core/alignment.h. Argon2 uses its CC0-1.0 option. Public-domain
attributions are informational and do not add restrictions. The GCC arithmetic
header's explicit permission covers its compiled contribution.

The compiler contains only the first four table entries; the runtime contains
all entries. The ajo-engine package ships this file; the ajo-engine-compiler
package ships a copy that omits the components absent from its binary.
