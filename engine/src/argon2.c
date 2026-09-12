#include <argon2.h>
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include "loop.h"
#include "pool.h"
#include "modules.h"
#include "runtime.internal.h"
#define AJO_ARGON2_MEMORY 19456
#define AJO_ARGON2_TIME 2
#define AJO_ARGON2_PARALLELISM 1
#define AJO_ARGON2_SALT 16
#define AJO_ARGON2_HASH 32
/* Every hash this engine produces carries these parameters; pinning the
   prefix on verify refuses a tampered PHC whose inflated m would let one
   login allocate gigabytes on the worker pool. */
#define AJO_ARGON2_PHC_PREFIX "$argon2id$v=19$m=19456,t=2,p=1$"
typedef struct {
	uint8_t *password; size_t password_length; uint8_t salt[AJO_ARGON2_SALT];
	char *phc; JSValue resolve, reject; int verify, match, error;
} AjoArgon2Job; /* Owns password, PHC storage, and both resolving functions. */

static void ajo_argon2_clear(void *data, size_t length) {
	volatile uint8_t *bytes = data;
	while (length) { bytes[--length] = 0; }
}
static void ajo_argon2_job_free(JSContext *ctx, AjoArgon2Job *job) {
	ajo_argon2_clear(job->password, job->password_length); free(job->password); free(job->phc);
	JS_FreeValue(ctx, job->resolve); JS_FreeValue(ctx, job->reject); free(job);
}
static int ajo_argon2_password(JSContext *ctx, JSValueConst value, AjoArgon2Job *job) {
	const uint8_t *source; const char *text = NULL;
	if (JS_IsString(value)) {
		text = JS_ToCStringLen(ctx, &job->password_length, value); source = (const uint8_t *)text;
		if (!text) { return -1; }
	} else if (JS_GetTypedArrayType(value) == JS_TYPED_ARRAY_UINT8) {
		source = JS_GetUint8Array(ctx, &job->password_length, value);
		if (!source && (job->password_length || JS_HasException(ctx))) { return -1; }
	} else { JS_ThrowTypeError(ctx, "password must be a string or Uint8Array"); return -1; }
	if (job->password_length) {
		job->password = malloc(job->password_length);
		if (!job->password) { JS_FreeCString(ctx, text); JS_ThrowOutOfMemory(ctx); return -1; }
		memcpy(job->password, source, job->password_length);
		if (text) { ajo_wtf8_fix_surrogates(job->password, job->password_length); }
	}
	JS_FreeCString(ctx, text); return 0;
}
static int ajo_argon2_random(JSContext *ctx, uint8_t *salt) {
	size_t offset = 0;
	while (offset < AJO_ARGON2_SALT) {
		ssize_t count = getrandom(salt + offset, AJO_ARGON2_SALT - offset, 0);
		if (count < 0 && errno == EINTR) { continue; }
		if (count <= 0) {
			JS_ThrowInternalError(ctx, "getrandom failed: %s", count ? strerror(errno) : "no bytes"); return -1;
		}
		offset += (size_t)count;
	}
	return 0;
}
static void ajo_argon2_run(void *opaque) {
	AjoArgon2Job *job = opaque;
	if (job->verify) {
		job->error = argon2_verify(job->phc, job->password, job->password_length, Argon2_id);
		if (job->error == ARGON2_OK) { job->match = 1; }
		else if (job->error == ARGON2_VERIFY_MISMATCH) { job->error = 0; }
	} else {
		job->error = argon2id_hash_encoded(AJO_ARGON2_TIME, AJO_ARGON2_MEMORY,
			AJO_ARGON2_PARALLELISM, job->password, job->password_length, job->salt,
			AJO_ARGON2_SALT, AJO_ARGON2_HASH, job->phc, argon2_encodedlen(AJO_ARGON2_TIME,
			AJO_ARGON2_MEMORY, AJO_ARGON2_PARALLELISM, AJO_ARGON2_SALT, AJO_ARGON2_HASH, Argon2_id));
	}
	ajo_argon2_clear(job->password, job->password_length);
}
static JSValue ajo_argon2_error(JSContext *ctx, int code, const char *message) {
	JSValue error = JS_NewError(ctx);
	if (JS_IsException(error) || JS_DefinePropertyValueStr(ctx, error, "message",
		JS_NewString(ctx, message), JS_PROP_C_W_E) < 0 || JS_DefinePropertyValueStr(ctx,
		error, "code", JS_NewInt32(ctx, code), JS_PROP_C_W_E) < 0) {
		JS_FreeValue(ctx, error); return JS_EXCEPTION;
	}
	return error;
}
static void ajo_argon2_finish(JSContext *ctx, AjoArgon2Job *job, JSValue value, int rejected) {
	JSValue called;
	if (JS_IsException(value)) { value = JS_GetException(ctx); rejected = 1; }
	called = JS_Call(ctx, rejected ? job->reject : job->resolve, JS_UNDEFINED, 1, (JSValueConst *)&value);
	JS_FreeValue(ctx, value);
	if (JS_IsException(called)) { ajo_loop_dump_exception(ctx); }
	else { JS_FreeValue(ctx, called); }
	ajo_argon2_job_free(ctx, job);
}
static void ajo_argon2_settle(JSContext *ctx, void *arg) {
	AjoArgon2Job *job = arg; JSValue value; int rejected = job->error != 0;
	value = rejected ? ajo_argon2_error(ctx, job->error, argon2_error_message(job->error)) :
		(job->verify ? JS_NewBool(ctx, job->match) : JS_NewString(ctx, job->phc));
	ajo_argon2_finish(ctx, job, value, rejected);
}
static void ajo_argon2_discard(JSContext *ctx, void *arg) {
	ajo_argon2_job_free(ctx, arg);
}
static JSValue ajo_argon2_start(JSContext *ctx, int argc, JSValueConst *argv,
	int verify, JSValueConst holder) {
	AjoPool *pool = ajo_crypto_module_pool(holder); AjoArgon2Job *job;
	JSValue functions[2] = { JS_UNDEFINED, JS_UNDEFINED }, promise, error;
	const char *phc = NULL; size_t phc_length = 0, encoded_length; int code;
	if (!pool) { return JS_ThrowInternalError(ctx, "crypto worker pool is unavailable"); }
	if (argc != (verify ? 2 : 1) || (verify && !JS_IsString(argv[0]))) {
		return JS_ThrowTypeError(ctx, verify ? "argon2Verify requires a PHC string and password" : "argon2Hash requires a password");
	}
	job = calloc(1, sizeof(*job));
	if (!job) { return JS_ThrowOutOfMemory(ctx); }
	job->resolve = job->reject = JS_UNDEFINED; job->verify = verify;
	if (verify) {
		phc = JS_ToCStringLen(ctx, &phc_length, argv[0]);
		if (!phc) { ajo_argon2_job_free(ctx, job); return JS_EXCEPTION; }
		if (memchr(phc, 0, phc_length)) {
			JS_FreeCString(ctx, phc); ajo_argon2_job_free(ctx, job); return JS_ThrowTypeError(ctx, "PHC string contains NUL");
		}
		job->phc = malloc(phc_length + 1);
		if (job->phc) { memcpy(job->phc, phc, phc_length + 1); }
		JS_FreeCString(ctx, phc);
		if (job->phc && strncmp(job->phc, AJO_ARGON2_PHC_PREFIX, strlen(AJO_ARGON2_PHC_PREFIX))) {
			ajo_argon2_job_free(ctx, job); return JS_ThrowTypeError(ctx, "argon2Verify hash has unexpected parameters");
		}
	} else {
		encoded_length = argon2_encodedlen(AJO_ARGON2_TIME, AJO_ARGON2_MEMORY,
			AJO_ARGON2_PARALLELISM, AJO_ARGON2_SALT, AJO_ARGON2_HASH, Argon2_id);
		job->phc = malloc(encoded_length);
	}
	if (!job->phc || ajo_argon2_password(ctx, argv[verify], job) < 0 ||
		(!verify && ajo_argon2_random(ctx, job->salt) < 0)) {
		if (!job->phc && !JS_HasException(ctx)) { JS_ThrowOutOfMemory(ctx); }
		ajo_argon2_job_free(ctx, job); return JS_EXCEPTION;
	}
	promise = JS_NewPromiseCapability(ctx, functions);
	if (JS_IsException(promise)) {
		JS_FreeValue(ctx, functions[0]); JS_FreeValue(ctx, functions[1]);
		ajo_argon2_job_free(ctx, job); return promise;
	}
	job->resolve = functions[0]; job->reject = functions[1];
	if (ajo_pool_submit(pool, ajo_argon2_run, ajo_argon2_settle,
		ajo_argon2_discard, job) < 0) {
		code = errno ? errno : ENOMEM; error = ajo_argon2_error(ctx, code, strerror(code));
		ajo_argon2_finish(ctx, job, error, 1);
	}
	return promise;
}
JSValue ajo_argon2_hash(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	(void)this_value; (void)magic; return ajo_argon2_start(ctx, argc, argv, 0, data[0]);
}
JSValue ajo_argon2_verify(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	(void)this_value; (void)magic; return ajo_argon2_start(ctx, argc, argv, 1, data[0]);
}
