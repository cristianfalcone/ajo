#ifndef AJO_VALIDATE_H
#define AJO_VALIDATE_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"
#include "artifact.h"

/* Copies a string of 1 to limit bytes without NUL into owned storage; any
   other value throws a TypeError naming label. Returns 0, or -1 with *output
   NULL. */
static inline int ajo_string(JSContext *ctx, JSValueConst value, const char *label,
	size_t limit, char **output)
{
	const char *text;
	size_t length;
	*output = NULL;
	if (!JS_IsString(value)) {
		JS_ThrowTypeError(ctx, "%s must be a string", label); return -1;
	}
	text = JS_ToCStringLen(ctx, &length, value);
	if (!text) return -1;
	if (!length || length > limit || memchr(text, 0, length))
		JS_ThrowTypeError(ctx, "%s must be 1 to %zu bytes and contain no NUL", label, limit);
	else if (!(*output = malloc(length + 1))) JS_ThrowOutOfMemory(ctx);
	else memcpy(*output, text, length + 1);
	JS_FreeCString(ctx, text);
	return *output ? 0 : -1;
}

static inline int ajo_validate_shape(JSContext *ctx, JSValueConst value,
	const char *const *fields, size_t count)
{
	JSPropertyEnum *properties = NULL;
	JSAtom atom;
	uint32_t length = 0;
	size_t field, index;
	int found, result = 0;
	if (!JS_IsObject(value) || JS_IsArray(value) || JS_IsProxy(value)) return 0;
	if (JS_GetOwnPropertyNames(ctx, &properties, &length, value,
		JS_GPN_STRING_MASK) < 0) return -1;
	if (length != count) goto done;
	for (field = 0; field < count; field++) {
		atom = JS_NewAtom(ctx, fields[field]);
		if (atom == JS_ATOM_NULL) { result = -1; goto done; }
		found = 0;
		for (index = 0; index < length; index++)
			found |= properties[index].atom == atom;
		JS_FreeAtom(ctx, atom);
		if (!found) goto done;
	}
	result = 1;
done:
	JS_FreePropertyEnum(ctx, properties, length);
	return result;
}

static inline int ajo_validate_relative_path(const char *path)
{
	const char *segment = path, *end;
	size_t length;
	if (!*path || *path == '/' || strchr(path, '\\')) return 0;
	for (;;) {
		end = strchr(segment, '/');
		length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
		if (!end) return 1;
		segment = end + 1;
	}
}

static inline int ajo_validate_absolute_path(const char *path)
{
	return path[0] == '/' && (!path[1] || ajo_validate_relative_path(path + 1));
}

static inline int ajo_validate_sha256_hex(const char *text)
{
	return strlen(text) == 64 && strspn(text, "0123456789abcdef") == 64;
}

/* Whether an absolute normalized path is root itself or beneath it; the
   match ends at a segment boundary, so /data never contains /database. */
static inline int ajo_fs_within(const char *root, size_t root_length, const char *path)
{
	return (root_length == 1 && root[0] == '/') ||
		(!strncmp(path, root, root_length) &&
		(!path[root_length] || path[root_length] == '/'));
}

static inline int ajo_validate_environment_name(const char *name)
{
	const unsigned char *byte = (const unsigned char *)name;
	if (!(byte[0] == '_' || (byte[0] >= 'A' && byte[0] <= 'Z') ||
		(byte[0] >= 'a' && byte[0] <= 'z'))) return 0;
	for (byte++; *byte; byte++)
		if (!(*byte == '_' || (*byte >= 'A' && *byte <= 'Z') ||
			(*byte >= 'a' && *byte <= 'z') ||
			(*byte >= '0' && *byte <= '9'))) return 0;
	return 1;
}

static inline int ajo_string_compare(const void *left, const void *right)
{
	return strcmp(*(const char *const *)left, *(const char *const *)right);
}

static inline void ajo_json_strings_free(char **items, size_t count)
{
	size_t index;
	for (index = 0; index < count; index++) free(items[index]);
	free(items);
}

/* Copies object[field], an array of at most limit strings that each pass
   ajo_string and check (when given). With sorted the array must already be
   strictly ascending; otherwise the copies are sorted and must be unique.
   Returns 0 with owned items, or -1 with nothing retained. */
static inline int ajo_json_strings(JSContext *ctx, JSValueConst object,
	const char *field, size_t limit, int (*check)(const char *), int sorted,
	char ***output, size_t *count)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field), item;
	int64_t length;
	size_t index;
	int copied;
	*output = NULL; *count = 0;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &length) < 0 || length < 0 ||
		(uint64_t)length > limit) goto failed;
	*output = length ? calloc((size_t)length, sizeof(**output)) : NULL;
	if (length && !*output) goto failed;
	*count = (size_t)length;
	for (index = 0; index < *count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		copied = ajo_string(ctx, item, field, AJO_ARTIFACT_STRING_LIMIT, &(*output)[index]);
		JS_FreeValue(ctx, item);
		if (copied < 0 || (check && !check((*output)[index])) ||
			(sorted && index && strcmp((*output)[index - 1], (*output)[index]) >= 0)) goto failed;
	}
	if (!sorted && *count > 1) qsort(*output, *count, sizeof(**output), ajo_string_compare);
	for (index = 1; !sorted && index < *count; index++)
		if (!strcmp((*output)[index - 1], (*output)[index])) goto failed;
	JS_FreeValue(ctx, value);
	return 0;
failed:
	JS_FreeValue(ctx, value); ajo_json_strings_free(*output, *count);
	*output = NULL; *count = 0;
	return -1;
}

#endif
