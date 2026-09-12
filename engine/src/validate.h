#ifndef AJO_VALIDATE_H
#define AJO_VALIDATE_H

#include <stddef.h>
#include <string.h>
#include "quickjs.h"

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
	const char *segment, *end;
	size_t length;
	if (path[0] != '/' || strchr(path, '\\')) return 0;
	if (!path[1]) return 1;
	for (segment = path + 1;; segment = end + 1) {
		end = strchr(segment, '/');
		length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
		if (!end) return 1;
	}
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

#endif
