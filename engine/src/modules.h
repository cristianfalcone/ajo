#ifndef AJO_MODULES_H
#define AJO_MODULES_H

#include "quickjs.h"

struct timespec;
typedef JSModuleDef *AjoRuntimeModuleInit(JSContext *ctx, const char *name);

JSModuleDef *ajo_http_module_init(JSContext *ctx, const char *name);
JSModuleDef *ajo_sqlite_module_init(JSContext *ctx, const char *name);
JSModuleDef *ajo_crypto_module_init(JSContext *ctx, const char *name);
JSModuleDef *ajo_net_module_init(JSContext *ctx, const char *name);
JSModuleDef *ajo_app_module_init(JSContext *ctx, const char *name);
JSModuleDef *ajo_fs_module_init(JSContext *ctx, const char *name);
JSModuleDef *ajo_ipc_module_init(JSContext *ctx, const char *name);
typedef struct { const char *path; size_t length; int fd; } AjoFsRoot; /* Borrows path; owns fd. */
typedef struct {
	char *const *fs_roots; size_t fs_root_count;
	char *const *ipc_pipes; size_t ipc_pipe_count;
	/* App-owned, opened once at configuration: each fs root in order, then
	   the realpath-resolved artifact root, which serves static reads only. */
	AjoFsRoot *roots;
} AjoRuntimeAuthority; /* Borrows artifact-owned declaration arrays. */
int ajo_app_configure(JSContext *ctx, const char *root, const char *data, char **argv, int argc,
	const AjoRuntimeAuthority *authority, const struct timespec *started);
const AjoRuntimeAuthority *ajo_app_authority(JSContext *ctx);
void ajo_app_cleanup(JSContext *ctx);
int ajo_fs_open(int root, const char *relative, int flags);
int ajo_fs_open_authorized(JSContext *ctx, const char *path, int flags,
	int include_artifact);
int ajo_fs_open_parent_authorized(JSContext *ctx, const char *path,
	const char *label, const char **base);
int ajo_fs_path_value(JSContext *ctx, JSValueConst value, const char *label,
	char **output);
JSValue ajo_static_files(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);

/* The runtime:* surface, one row per module: name, loader and export names.
   The compiler links App code against stubs built from it and the engine
   declares these exports before each binding sets them, so a binding literal
   that drifts from its row fails at first import. */
#define AJO_RUNTIME_MODULES(X) \
	X("runtime:http", ajo_http_module_init, "serve", "files") \
	X("runtime:sqlite", ajo_sqlite_module_init, "default", "backup") \
	X("runtime:crypto", ajo_crypto_module_init, "randomBytes", "randomUUID", \
		"sha256", "hmacSha256", "timingSafeEqual", "createHash", "argon2Hash", \
		"argon2Verify", "validatePublicKey", "verify", "ageEncryptFile", \
		"generateKeyPair", "sign") \
	X("runtime:net", ajo_net_module_init, "request") \
	X("runtime:app", ajo_app_module_init, "default") \
	X("runtime:fs", ajo_fs_module_init, "readText", "readBytes", "sha256File", \
		"stat", "statfs", "listDirectory", "makeDirectory", "removeFile", \
		"watchDirectory", "writeAtomic", "writeBytesCreate", "diffPages", \
		"applyPages") \
	X("runtime:ipc", ajo_ipc_module_init, "writePipe")

struct AjoPool;
struct AjoPool *ajo_crypto_module_pool(JSValueConst holder);
JSValue ajo_argon2_hash(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data);
JSValue ajo_argon2_verify(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data);
JSValue ajo_validate_public_key(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);
JSValue ajo_verify_signature(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);
JSValue ajo_age_encrypt_file(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);
JSValue ajo_generate_key_pair(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);
JSValue ajo_sign_message(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);
JSValue ajo_diff_pages(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data);
JSValue ajo_apply_pages(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data);

#endif
