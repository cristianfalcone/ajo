#ifndef AJO_MODULES_H
#define AJO_MODULES_H

#include "quickjs.h"

struct timespec;
typedef JSModuleDef *AjoRuntimeModuleInit(JSContext *ctx);

JSModuleDef *ajo_http_module_init(JSContext *ctx);
JSModuleDef *ajo_sqlite_module_init(JSContext *ctx);
JSModuleDef *ajo_crypto_module_init(JSContext *ctx);
JSModuleDef *ajo_net_module_init(JSContext *ctx);
JSModuleDef *ajo_app_module_init(JSContext *ctx);
JSModuleDef *ajo_fs_module_init(JSContext *ctx);
JSModuleDef *ajo_ipc_module_init(JSContext *ctx);
typedef struct {
	char *const *fs_roots; size_t fs_root_count;
	char *const *ipc_pipes; size_t ipc_pipe_count;
	const char *artifact_root; /* Borrows the App-owned, realpath-resolved root; static reads only. */
} AjoRuntimeAuthority; /* Borrows artifact-owned declaration arrays. */
int ajo_app_configure(JSContext *ctx, const char *root, char **argv, int argc,
	const AjoRuntimeAuthority *authority, const struct timespec *started);
const AjoRuntimeAuthority *ajo_app_authority(JSContext *ctx);
void ajo_app_cleanup(JSContext *ctx);
int ajo_fs_open_authorized(JSContext *ctx, const char *path, int flags);
int ajo_fs_open_static_authorized(JSContext *ctx, const char *path, int flags);
int ajo_fs_require_static_authority(JSContext *ctx, const char *path);
int ajo_fs_open_parent_authorized(JSContext *ctx, const char *path,
	const char **base);
int ajo_fs_path_value(JSContext *ctx, JSValueConst value, const char *label,
	char **output);
int ajo_fs_within(const char *root, size_t root_length, const char *path);
JSValue ajo_static_files(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);

#define AJO_HTTP_MODULE "runtime:http"
#define AJO_HTTP_SERVE_EXPORT "serve"
#define AJO_HTTP_FILES_EXPORT "files"
#define AJO_SQLITE_MODULE "runtime:sqlite"
#define AJO_SQLITE_DEFAULT_EXPORT "default"
#define AJO_SQLITE_BACKUP_EXPORT "backup"
#define AJO_CRYPTO_MODULE "runtime:crypto"
#define AJO_CRYPTO_RANDOM_BYTES_EXPORT "randomBytes"
#define AJO_CRYPTO_RANDOM_UUID_EXPORT "randomUUID"
#define AJO_CRYPTO_SHA256_EXPORT "sha256"
#define AJO_CRYPTO_HMAC_SHA256_EXPORT "hmacSha256"
#define AJO_CRYPTO_TIMING_SAFE_EQUAL_EXPORT "timingSafeEqual"
#define AJO_CRYPTO_CREATE_HASH_EXPORT "createHash"
#define AJO_CRYPTO_CREATE_HMAC_EXPORT "createHmac"
#define AJO_CRYPTO_ARGON2_HASH_EXPORT "argon2Hash"
#define AJO_CRYPTO_ARGON2_VERIFY_EXPORT "argon2Verify"
#define AJO_CRYPTO_VALIDATE_PUBLIC_KEY_EXPORT "validatePublicKey"
#define AJO_CRYPTO_VERIFY_EXPORT "verify"
#define AJO_CRYPTO_AGE_ENCRYPT_FILE_EXPORT "ageEncryptFile"
#define AJO_CRYPTO_GENERATE_KEY_PAIR_EXPORT "generateKeyPair"
#define AJO_CRYPTO_SIGN_EXPORT "sign"
#define AJO_NET_MODULE "runtime:net"
#define AJO_NET_REQUEST_EXPORT "request"
#define AJO_APP_MODULE "runtime:app"
#define AJO_APP_DEFAULT_EXPORT "default"
#define AJO_FS_MODULE "runtime:fs"
#define AJO_FS_READ_TEXT_EXPORT "readText"
#define AJO_FS_READ_RANGE_EXPORT "readRange"
#define AJO_FS_READ_BYTES_EXPORT "readBytes"
#define AJO_FS_SHA256_FILE_EXPORT "sha256File"
#define AJO_FS_STAT_EXPORT "stat"
#define AJO_FS_STATFS_EXPORT "statfs"
#define AJO_FS_LIST_DIRECTORY_EXPORT "listDirectory"
#define AJO_FS_MAKE_DIRECTORY_EXPORT "makeDirectory"
#define AJO_FS_REMOVE_FILE_EXPORT "removeFile"
#define AJO_FS_WATCH_DIRECTORY_EXPORT "watchDirectory"
#define AJO_FS_WRITE_ATOMIC_EXPORT "writeAtomic"
#define AJO_FS_WRITE_BYTES_ATOMIC_EXPORT "writeBytesAtomic"
#define AJO_FS_WRITE_BYTES_CREATE_EXPORT "writeBytesCreate"
#define AJO_FS_DIFF_PAGES_EXPORT "diffPages"
#define AJO_FS_APPLY_PAGES_EXPORT "applyPages"
#define AJO_IPC_MODULE "runtime:ipc"
#define AJO_IPC_WRITE_PIPE_EXPORT "writePipe"
#define AJO_DEFINE_RUNTIME_EXPORTS \
	static const char *const ajo_http_export_names[] = \
		{ AJO_HTTP_SERVE_EXPORT, AJO_HTTP_FILES_EXPORT, NULL }; \
	static const char *const ajo_sqlite_export_names[] = \
		{ AJO_SQLITE_DEFAULT_EXPORT, AJO_SQLITE_BACKUP_EXPORT, NULL }; \
	static const char *const ajo_crypto_export_names[] = { \
		AJO_CRYPTO_RANDOM_BYTES_EXPORT, AJO_CRYPTO_RANDOM_UUID_EXPORT, \
		AJO_CRYPTO_SHA256_EXPORT, AJO_CRYPTO_HMAC_SHA256_EXPORT, \
		AJO_CRYPTO_TIMING_SAFE_EQUAL_EXPORT, AJO_CRYPTO_CREATE_HASH_EXPORT, \
		AJO_CRYPTO_CREATE_HMAC_EXPORT, AJO_CRYPTO_ARGON2_HASH_EXPORT, \
		AJO_CRYPTO_ARGON2_VERIFY_EXPORT, AJO_CRYPTO_VALIDATE_PUBLIC_KEY_EXPORT, \
		AJO_CRYPTO_VERIFY_EXPORT, AJO_CRYPTO_AGE_ENCRYPT_FILE_EXPORT, \
		AJO_CRYPTO_GENERATE_KEY_PAIR_EXPORT, AJO_CRYPTO_SIGN_EXPORT, NULL \
	}; \
	static const char *const ajo_net_export_names[] = \
		{ AJO_NET_REQUEST_EXPORT, NULL }; \
	static const char *const ajo_app_export_names[] = \
		{ AJO_APP_DEFAULT_EXPORT, NULL }; \
	static const char *const ajo_fs_export_names[] = { \
		AJO_FS_READ_TEXT_EXPORT, AJO_FS_READ_RANGE_EXPORT, AJO_FS_READ_BYTES_EXPORT, \
		AJO_FS_SHA256_FILE_EXPORT, AJO_FS_STAT_EXPORT, AJO_FS_STATFS_EXPORT, \
		AJO_FS_LIST_DIRECTORY_EXPORT, AJO_FS_MAKE_DIRECTORY_EXPORT, \
		AJO_FS_REMOVE_FILE_EXPORT, AJO_FS_WATCH_DIRECTORY_EXPORT, \
		AJO_FS_WRITE_ATOMIC_EXPORT, AJO_FS_WRITE_BYTES_ATOMIC_EXPORT, \
		AJO_FS_WRITE_BYTES_CREATE_EXPORT, \
		AJO_FS_DIFF_PAGES_EXPORT, AJO_FS_APPLY_PAGES_EXPORT, NULL \
	}; \
	static const char *const ajo_ipc_export_names[] = \
		{ AJO_IPC_WRITE_PIPE_EXPORT, NULL };
#define AJO_RUNTIME_MODULES(X) \
	X(AJO_HTTP_MODULE, ajo_http_module_init, ajo_http_export_names) \
	X(AJO_SQLITE_MODULE, ajo_sqlite_module_init, ajo_sqlite_export_names) \
	X(AJO_CRYPTO_MODULE, ajo_crypto_module_init, ajo_crypto_export_names) \
	X(AJO_NET_MODULE, ajo_net_module_init, ajo_net_export_names) \
	X(AJO_APP_MODULE, ajo_app_module_init, ajo_app_export_names) \
	X(AJO_FS_MODULE, ajo_fs_module_init, ajo_fs_export_names) \
	X(AJO_IPC_MODULE, ajo_ipc_module_init, ajo_ipc_export_names)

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
