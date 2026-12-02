#ifndef AJO_RUNTIME_INTERNAL_H
#define AJO_RUNTIME_INTERNAL_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"
#include "wipe.h"

/* Defines an own writable, enumerable, configurable property; consumes value. */
static inline int ajo_set(JSContext *ctx, JSValueConst object, const char *name,
	JSValue value)
{
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E);
}

/* ajo_set that consumes *value and leaves it undefined on every path. */
static inline int ajo_put(JSContext *ctx, JSValueConst object, const char *name,
	JSValue *value)
{
	int result = ajo_set(ctx, object, name, *value);
	*value = JS_UNDEFINED;
	return result;
}

/* An Error with name (unless NULL), message and code (unless undefined) as
   own properties. Consumes code; returns an owned error or JS_EXCEPTION. */
static inline JSValue ajo_error(JSContext *ctx, const char *name,
	const char *message, JSValue code)
{
	JSValue error = JS_NewError(ctx);
	if (JS_IsException(error) ||
		(name && ajo_set(ctx, error, "name", JS_NewString(ctx, name)) < 0) ||
		ajo_set(ctx, error, "message", JS_NewString(ctx, message)) < 0 ||
		(!JS_IsUndefined(code) && ajo_put(ctx, error, "code", &code) < 0)) {
		JS_FreeValue(ctx, code); JS_FreeValue(ctx, error);
		return JS_EXCEPTION;
	}
	return error;
}

/* Borrows Uint8Array data until the next JS call, or owns a string's bytes. */
typedef struct { const uint8_t *data; size_t length; uint8_t *owned; } AjoBytes;

/* Reads a string as WHATWG UTF-8 into owned storage, or borrows a
   Uint8Array; any other value throws a TypeError naming label. */
static inline int ajo_utf8_bytes(JSContext *ctx, JSValueConst value,
	const char *label, AjoBytes *bytes)
{
	const char *text;
	uint8_t *owned;
	size_t index;
	memset(bytes, 0, sizeof(*bytes));
	if (JS_GetTypedArrayType(value) == JS_TYPED_ARRAY_UINT8) {
		bytes->data = JS_GetUint8Array(ctx, &bytes->length, value);
		return bytes->data ? 0 : -1;
	}
	if (!JS_IsString(value)) {
		JS_ThrowTypeError(ctx, "%s must be a string or Uint8Array", label); return -1;
	}
	text = JS_ToCStringLen(ctx, &bytes->length, value);
	if (!text) return -1;
	owned = malloc(bytes->length ? bytes->length : 1);
	if (!owned) { JS_FreeCString(ctx, text); JS_ThrowOutOfMemory(ctx); return -1; }
	memcpy(owned, text, bytes->length); JS_FreeCString(ctx, text);
	/* QuickJS hands lone surrogates to C as WTF-8 (ED A0-BF 80-BF), while
	   WHATWG encoding replaces each with U+FFFD. The encodings have the same
	   length, so each surrogate triple is overwritten in place. */
	for (index = 0; index + 2 < bytes->length; index++)
		if (owned[index] == 0xED && owned[index + 1] >= 0xA0 && owned[index + 1] <= 0xBF &&
			owned[index + 2] >= 0x80 && owned[index + 2] <= 0xBF) {
			owned[index] = 0xEF; owned[index + 1] = 0xBF; owned[index + 2] = 0xBD; index += 2;
		}
	bytes->data = bytes->owned = owned;
	return 0;
}

/* Wipes and frees owned bytes; borrowed bytes stay with their array. */
static inline void ajo_bytes_free(AjoBytes *bytes)
{
	if (bytes->owned) ajo_wipe(bytes->owned, bytes->length);
	free(bytes->owned);
	memset(bytes, 0, sizeof(*bytes));
}

/* Initializes PSA crypto before any RNG or key use, throwing one fail-closed
   error when it cannot. Returns 0 or -1. */
int ajo_psa_ready(JSContext *ctx);

#endif
