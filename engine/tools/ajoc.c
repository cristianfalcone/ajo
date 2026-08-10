#define _GNU_SOURCE 1
#include <dirent.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "quickjs.h"
#include "quickjs-libc.h"
#include "../host/artifact.h"
#include "../host/sha256.h"
#include "../host/runtime_modules.h"
AJO_DEFINE_RUNTIME_EXPORTS
#define AJO_DESCRIPTOR_LIMIT (1024 * 1024)
typedef struct { char **items; size_t count; } Strings;
typedef struct {
	char *name, *file, *output;
	char hash[65];
	JSModuleDef *module;
	Strings imports, globals, opcodes, properties, source_globals, source_imports;
	Strings uncertainty;
	int dynamic_global, seen;
} Module;
typedef struct { char *file; size_t size; char hash[65]; } Asset;
typedef struct { char *name, *module; } Migration;
typedef struct {
	char *root, *entry, *client; Module *modules; size_t module_count;
	char **capabilities; size_t capability_count; char **required, **optional;
	size_t required_count, optional_count; Migration *migrations; size_t migration_count;
	char **fs_roots; size_t fs_root_count; char **ipc_pipes; size_t ipc_pipe_count;
	Asset *assets; size_t asset_count; char scan_hash[65]; int data_required, closed;
} Build;
typedef struct { const char *name; } Feature;
#define AJO_FEATURE_ENTRY(identifier, name, supported) {name},
static const Feature features[] = { AJO_ARTIFACT_FEATURES(AJO_FEATURE_ENTRY) };
#undef AJO_FEATURE_ENTRY
static int fail(const char *format, const char *detail)
{
	fputs("[ajo] [error] ", stderr); fprintf(stderr, format, detail); fputc('\n', stderr); return -1;
}
static char *copy_text(JSContext *ctx, JSValueConst value)
{
	const char *text; size_t length; char *copy = NULL;
	if (!JS_IsString(value)) return NULL;
	text = JS_ToCStringLen(ctx, &length, value);
	if (text && length && length <= AJO_ARTIFACT_STRING_LIMIT && !memchr(text, 0, length)) {
		copy = malloc(length + 1); if (copy) memcpy(copy, text, length + 1); else JS_ThrowOutOfMemory(ctx);
	}
	JS_FreeCString(ctx, text); return copy;
}
static char *property_string(JSContext *ctx, JSValueConst object, const char *name)
{
	JSValue value = JS_GetPropertyStr(ctx, object, name); char *text = JS_IsException(value) ? NULL : copy_text(ctx, value);
	JS_FreeValue(ctx, value); return text;
}
static int shape(JSContext *ctx, JSValueConst value, const char *const *fields, size_t count)
{
	JSPropertyEnum *properties = NULL; JSAtom atom; uint32_t length = 0; size_t field, index; int found, result = 0;
	if (!JS_IsObject(value) || JS_IsArray(value) || JS_IsProxy(value)) return 0;
	if (JS_GetOwnPropertyNames(ctx, &properties, &length, value, JS_GPN_STRING_MASK) < 0) return -1;
	if (length != count) goto done;
	for (field = 0; field < count; field++) {
		atom = JS_NewAtom(ctx, fields[field]); if (atom == JS_ATOM_NULL) { result = -1; goto done; }
		found = 0; for (index = 0; index < length; index++) found |= properties[index].atom == atom;
		JS_FreeAtom(ctx, atom); if (!found) goto done;
	}
	result = 1;
done:
	JS_FreePropertyEnum(ctx, properties, length); return result;
}
static int safe_relative(const char *path)
{
	const char *segment = path, *end; size_t length;
	if (!*path || *path == '/' || strchr(path, '\\')) return 0;
	for (;;) {
		end = strchr(segment, '/'); length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
		if (!end) { return 1; }
		segment = end + 1;
	}
}
static int absolute_path(const char *path)
{
	const char *segment, *end; size_t length;
	if (path[0] != '/' || strchr(path, '\\')) return 0;
	if (!path[1]) return 1;
	for (segment = path + 1;; segment = end + 1) {
		end = strchr(segment, '/'); length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
		if (!end) return 1;
	}
}
static char *resolve_path(const char *root, const char *name, int directory, int no_link)
{
	struct stat info; size_t root_length = strlen(root), length; char *joined, *resolved;
	if (!safe_relative(name)) return NULL;
	length = root_length + strlen(name) + 2; joined = malloc(length); if (!joined) return NULL;
	snprintf(joined, length, "%s/%s", root, name);
	if ((no_link ? lstat(joined, &info) : stat(joined, &info)) < 0 || (no_link && S_ISLNK(info.st_mode))) {
		free(joined); return NULL;
	}
	resolved = realpath(joined, NULL); free(joined); if (!resolved) return NULL;
	if (strncmp(resolved, root, root_length) || (root[root_length - 1] != '/' && resolved[root_length] != '/') ||
		stat(resolved, &info) < 0 || (directory ? !S_ISDIR(info.st_mode) : !S_ISREG(info.st_mode))) {
		free(resolved); return NULL;
	}
	return resolved;
}
static int env_name(const char *name)
{
	const unsigned char *byte = (const unsigned char *)name;
	if (!(byte[0] == '_' || (byte[0] >= 'A' && byte[0] <= 'Z') || (byte[0] >= 'a' && byte[0] <= 'z'))) return 0;
	for (byte++; *byte; byte++) if (!(*byte == '_' || (*byte >= 'A' && *byte <= 'Z') ||
		(*byte >= 'a' && *byte <= 'z') || (*byte >= '0' && *byte <= '9'))) return 0;
	return 1;
}
static int runtime_known(const char *name)
{
#define AJO_KNOWN(module_name, init, exports) if (!strcmp(name, module_name)) return 1;
	AJO_RUNTIME_MODULES(AJO_KNOWN)
#undef AJO_KNOWN
	return 0;
}
static int compare_string(const void *left, const void *right)
{
	return strcmp(*(const char *const *)left, *(const char *const *)right);
}
static int strings_add(JSContext *ctx, Strings *strings, const char *text)
{
	char **items;
	size_t index;
	for (index = 0; index < strings->count; index++)
		if (!strcmp(strings->items[index], text)) return 0;
	if (strings->count == AJO_ARTIFACT_ITEM_LIMIT)
		return JS_ThrowInternalError(ctx, "too many scan evidence items"), -1;
	items = realloc(strings->items, (strings->count + 1) * sizeof(*items));
	if (!items) return JS_ThrowOutOfMemory(ctx), -1;
	strings->items = items;
	items[strings->count] = strdup(text);
	if (!items[strings->count]) return JS_ThrowOutOfMemory(ctx), -1;
	strings->count++;
	return 0;
}
static void strings_sort(Strings *strings)
{
	if (strings->count > 1)
		qsort(strings->items, strings->count, sizeof(*strings->items), compare_string);
}
static int strings_has(const Strings *strings, const char *text)
{
	size_t index;
	for (index = 0; index < strings->count; index++)
		if (!strcmp(strings->items[index], text)) return 1;
	return 0;
}
static int strings_merge(JSContext *ctx, Strings *target, const Strings *source)
{
	size_t index;
	for (index = 0; index < source->count; index++)
		if (strings_add(ctx, target, source->items[index])) return -1;
	return 0;
}
static void strings_free(Strings *strings)
{
	size_t index;
	for (index = 0; index < strings->count; index++) free(strings->items[index]);
	free(strings->items);
	memset(strings, 0, sizeof(*strings));
}
static int string_array(JSContext *ctx, JSValueConst object, const char *field,
	char ***output, size_t *count, int environment, int capability)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field), item = JS_UNDEFINED; int64_t length; size_t index;
	*output = NULL; *count = 0;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &length) < 0 || length < 0 ||
		length > (environment || capability ? AJO_ARTIFACT_CAPABILITY_LIMIT : AJO_ARTIFACT_ITEM_LIMIT)) goto failed;
	*output = length ? calloc((size_t)length, sizeof(**output)) : NULL; if (length && !*output) goto failed;
	*count = (size_t)length;
	for (index = 0; index < *count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index); (*output)[index] = copy_text(ctx, item);
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
		if (!(*output)[index] || (environment && !env_name((*output)[index])) ||
			(capability && !runtime_known((*output)[index]))) goto failed;
	}
	if (*count > 1) qsort(*output, *count, sizeof(**output), compare_string);
	for (index = 1; index < *count; index++) if (!strcmp((*output)[index - 1], (*output)[index])) goto failed;
	JS_FreeValue(ctx, value); return 0;
failed:
	JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); return -1;
}
static int path_array(JSContext *ctx, JSValueConst object, const char *field,
	char ***output, size_t *count)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field), item = JS_UNDEFINED;
	int64_t length; size_t index;
	*output = NULL; *count = 0;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &length) < 0 || length < 0 ||
		length > AJO_ARTIFACT_CAPABILITY_LIMIT) goto failed;
	*output = length ? calloc((size_t)length, sizeof(**output)) : NULL;
	if (length && !*output) goto failed;
	*count = (size_t)length;
	for (index = 0; index < *count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		(*output)[index] = copy_text(ctx, item); JS_FreeValue(ctx, item); item = JS_UNDEFINED;
		if (!(*output)[index] || !absolute_path((*output)[index])) goto failed;
	}
	if (*count > 1) qsort(*output, *count, sizeof(**output), compare_string);
	for (index = 1; index < *count; index++) if (!strcmp((*output)[index - 1], (*output)[index])) goto failed;
	JS_FreeValue(ctx, value); return 0;
failed:
	JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); return -1;
}
static Module *find_module(Build *build, const char *name)
{
	size_t index; for (index = 0; index < build->module_count; index++)
		if (!strcmp(build->modules[index].name, name)) return &build->modules[index];
	return NULL;
}
static int parse_descriptor(JSContext *ctx, const char *input, Build *build)
{
	static const char *const fields[] = {"schema", "entry", "modules", "client", "migrations", "env", "data", "fs", "ipc", "capabilities"};
	static const char *const fields_no_client[] = {"schema", "entry", "modules", "migrations", "env", "data", "fs", "ipc", "capabilities"};
	static const char *const env_fields[] = {"required", "optional"}, *const data_fields[] = {"required"};
	static const char *const fs_fields[] = {"roots"}, *const ipc_fields[] = {"pipes"};
	static const char *const migration_fields[] = {"name", "module"};
	JSValue root = JS_UNDEFINED, value = JS_UNDEFINED, item = JS_UNDEFINED; uint8_t *bytes = NULL;
	char *path = NULL, *slash, *client_path = NULL; struct stat info; size_t length, index, other; int64_t count; double schema; int valid, result = -1;
	path = realpath(input, NULL); if (!path || stat(path, &info) < 0 || !S_ISREG(info.st_mode) || info.st_size > AJO_DESCRIPTOR_LIMIT) {
		fail("cannot read descriptor %s", input); goto done;
	}
	bytes = js_load_file(ctx, &length, path); if (!bytes) { fail("cannot read descriptor %s", input); goto done; }
	root = JS_ParseJSON(ctx, (char *)bytes, length, path); js_free(ctx, bytes); bytes = NULL;
	if (JS_IsException(root)) { fail("invalid descriptor %s", path); goto done; }
	valid = shape(ctx, root, fields, 10); if (!valid) valid = shape(ctx, root, fields_no_client, 9);
	if (valid <= 0) { fail("descriptor has invalid fields: %s", path); goto done; }
	value = JS_GetPropertyStr(ctx, root, "schema");
	if (!JS_IsNumber(value) || JS_ToFloat64(ctx, &schema, value) < 0 || schema != 1) { fail("descriptor schema must be 1: %s", path); goto done; }
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	slash = strrchr(path, '/'); if (!slash) { fail("cannot resolve descriptor directory: %s", path); goto done; }
	*slash = 0; build->root = strdup(*path ? path : "/"); *slash = '/'; build->closed = 1;
	build->entry = property_string(ctx, root, "entry"); if (!build->root || !build->entry || !safe_relative(build->entry)) { fail("descriptor entry is invalid: %s", path); goto done; }
	value = JS_GetPropertyStr(ctx, root, "modules");
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0 || count < 1 || count > AJO_ARTIFACT_ITEM_LIMIT) { fail("descriptor modules are invalid: %s", path); goto done; }
	build->modules = calloc((size_t)count, sizeof(*build->modules)); if (!build->modules) goto done; build->module_count = (size_t)count;
	for (index = 0; index < build->module_count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index); build->modules[index].name = copy_text(ctx, item);
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
		if (!build->modules[index].name || !safe_relative(build->modules[index].name) ||
			!strncmp(build->modules[index].name, "runtime:", 8) ||
			!(build->modules[index].file = resolve_path(build->root, build->modules[index].name, 0, 0))) {
			fail("descriptor module is invalid: %s", build->modules[index].name ? build->modules[index].name : path); goto done;
		}
		for (other = 0; other < index; other++) if (!strcmp(build->modules[other].name, build->modules[index].name) ||
			!strcmp(build->modules[other].file, build->modules[index].file)) { fail("duplicate descriptor module: %s", build->modules[index].name); goto done; }
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	if (!find_module(build, build->entry)) { fail("descriptor entry is not in modules: %s", build->entry); goto done; }
	value = JS_GetPropertyStr(ctx, root, "client");
	if (!JS_IsUndefined(value)) {
		build->client = copy_text(ctx, value); client_path = build->client ? resolve_path(build->root, build->client, 1, 1) : NULL;
		if (!client_path) { fail("descriptor client is invalid: %s", path); goto done; }
		free(client_path); client_path = NULL;
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	value = JS_GetPropertyStr(ctx, root, "env"); if (shape(ctx, value, env_fields, 2) != 1 ||
		string_array(ctx, value, "required", &build->required, &build->required_count, 1, 0) ||
		string_array(ctx, value, "optional", &build->optional, &build->optional_count, 1, 0)) { fail("descriptor env is invalid: %s", path); goto done; }
	for (index = 0; index < build->required_count; index++) for (other = 0; other < build->optional_count; other++)
		if (!strcmp(build->required[index], build->optional[other])) { fail("descriptor env name is both required and optional: %s", build->required[index]); goto done; }
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "data");
	if (shape(ctx, value, data_fields, 1) != 1) { fail("descriptor data is invalid: %s", path); goto done; }
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "data"); item = JS_GetPropertyStr(ctx, value, "required");
	if (!JS_IsBool(item)) { fail("descriptor data.required must be boolean: %s", path); goto done; } build->data_required = JS_ToBool(ctx, item);
	JS_FreeValue(ctx, item); item = JS_UNDEFINED; JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	value = JS_GetPropertyStr(ctx, root, "fs");
	if (shape(ctx, value, fs_fields, 1) != 1 || path_array(ctx, value, "roots", &build->fs_roots, &build->fs_root_count)) {
		fail("descriptor fs roots are invalid: %s", path); goto done;
	}
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "ipc");
	if (shape(ctx, value, ipc_fields, 1) != 1 || path_array(ctx, value, "pipes", &build->ipc_pipes, &build->ipc_pipe_count)) {
		fail("descriptor ipc pipes are invalid: %s", path); goto done;
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	if (string_array(ctx, root, "capabilities", &build->capabilities, &build->capability_count, 0, 1)) { fail("descriptor capabilities are invalid: %s", path); goto done; }
	value = JS_GetPropertyStr(ctx, root, "migrations");
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0 || count < 0 || count > AJO_ARTIFACT_ITEM_LIMIT) { fail("descriptor migrations are invalid: %s", path); goto done; }
	build->migrations = count ? calloc((size_t)count, sizeof(*build->migrations)) : NULL; if (count && !build->migrations) goto done; build->migration_count = (size_t)count;
	for (index = 0; index < build->migration_count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		if (shape(ctx, item, migration_fields, 2) != 1 || !(build->migrations[index].name = property_string(ctx, item, "name")) ||
			!(build->migrations[index].module = property_string(ctx, item, "module")) || !find_module(build, build->migrations[index].module)) {
			fail("descriptor migration is invalid: %s", build->migrations[index].name ? build->migrations[index].name : path); goto done;
		}
		for (other = 0; other < index; other++) if (!strcmp(build->migrations[other].name, build->migrations[index].name)) {
			fail("duplicate descriptor migration: %s", build->migrations[index].name); goto done;
		}
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	result = 0;
done:
	free(client_path); free(path); js_free(ctx, bytes); JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); JS_FreeValue(ctx, root); return result;
}
static int runtime_stub_init(JSContext *ctx, JSModuleDef *module) { (void)ctx; (void)module; return 0; }
static JSModuleDef *runtime_stub(JSContext *ctx, const char *name)
{
	JSModuleDef *module; const char *const *export_name;
#define AJO_STUB(module_name, init, exports) if (!strcmp(name, module_name)) { \
	module = JS_NewCModule(ctx, module_name, runtime_stub_init); \
	for (export_name = exports; module && *export_name; export_name++) { \
		if (JS_AddModuleExport(ctx, module, *export_name) < 0) { return NULL; } \
	} \
	return module; }
	AJO_RUNTIME_MODULES(AJO_STUB)
#undef AJO_STUB
	return NULL;
}
static int record_atom(JSContext *ctx, Strings *target, JSAtom atom)
{
	const char *text;
	size_t length;
	int result = 0;
	text = JS_AtomToCStringLen(ctx, &length, atom);
	if (!text) return -1;
	if (length > AJO_ARTIFACT_STRING_LIMIT || memchr(text, 0, length)) {
		JS_ThrowInternalError(ctx,
			"bytecode atom is not representable in scan evidence");
		result = -1;
	} else if (length)
		result = strings_add(ctx, target, text);
	JS_FreeCString(ctx, text);
	return result;
}
static int visit_source(JSContext *ctx, int kind, JSAtom atom, void *opaque)
{
	Module *module = opaque;
	switch (kind) {
	case JS_SOURCE_EVIDENCE_DYNAMIC_IMPORT:
		return atom == JS_ATOM_NULL ?
			strings_add(ctx, &module->uncertainty,
				"module-graph:dynamic-import") :
			record_atom(ctx, &module->source_imports, atom);
	case JS_SOURCE_EVIDENCE_COMPUTED_GLOBAL:
		return record_atom(ctx, &module->source_globals, atom);
	case JS_SOURCE_EVIDENCE_DYNAMIC_GLOBAL:
		module->dynamic_global = 1;
		return 0;
	default:
		return JS_ThrowInternalError(ctx, "unknown source evidence kind"), -1;
	}
}
static int record_capability(JSContext *ctx, Build *build, const char *name)
{
	char **items; size_t index; for (index = 0; index < build->capability_count; index++) if (!strcmp(build->capabilities[index], name)) return 0;
	if (build->capability_count == AJO_ARTIFACT_CAPABILITY_LIMIT) return JS_ThrowInternalError(ctx, "too many capabilities"), -1;
	items = realloc(build->capabilities, (build->capability_count + 1) * sizeof(*items)); if (!items) return JS_ThrowOutOfMemory(ctx), -1;
	build->capabilities = items; items[build->capability_count] = strdup(name); if (!items[build->capability_count]) return JS_ThrowOutOfMemory(ctx), -1;
	build->capability_count++; return 0;
}
static int record_import(JSContext *ctx, Build *build, const char *base,
	const char *name)
{
	Module *module;
	if (!strncmp(name, "runtime:", 8)) return 0;
	module = find_module(build, base);
	if (!module)
		return JS_ThrowInternalError(ctx, "scan importer '%s' is not in the emitted graph", base), -1;
	return strings_add(ctx, &module->imports, name);
}
static char *normalize_module(JSContext *ctx, const char *base, const char *name, void *opaque)
{
	Build *build = opaque; Module *module, *importer; char *joined, *resolved, *result; const char *slash; size_t length, index;
	if (!strncmp(name, "runtime:", 8)) {
		if (runtime_known(name)) return js_strdup(ctx, name);
		JS_ThrowReferenceError(ctx, "unknown module '%s' imported by '%s'", name, base); return NULL;
	}
	if (strncmp(name, "./", 2) && strncmp(name, "../", 3)) {
		if (!build->closed) {
			result = js_strdup(ctx, name);
			if (result && record_import(ctx, build, base, result)) { js_free(ctx, result); return NULL; }
			return result;
		}
		JS_ThrowReferenceError(ctx, "module '%s' imported by '%s' is not relative or runtime", name, base); return NULL;
	}
	importer = find_module(build, base); slash = strrchr(build->closed && importer ? importer->file : base, '/');
	if (!slash) { JS_ThrowReferenceError(ctx, "cannot resolve module '%s' imported by '%s'", name, base); return NULL; }
	length = (size_t)(slash - (build->closed && importer ? importer->file : base)) + strlen(name) + 2;
	joined = malloc(length); if (!joined) return JS_ThrowOutOfMemory(ctx), NULL;
	snprintf(joined, length, "%.*s/%s", (int)(slash - (build->closed && importer ? importer->file : base)), build->closed && importer ? importer->file : base, name);
	resolved = realpath(joined, NULL); free(joined);
	if (!resolved) { JS_ThrowReferenceError(ctx, "module '%s' imported by '%s' is missing", name, base); return NULL; }
	if (!build->closed) {
		result = js_strdup(ctx, resolved); free(resolved);
		if (result && record_import(ctx, build, base, result)) { js_free(ctx, result); return NULL; }
		return result;
	}
	module = NULL; for (index = 0; index < build->module_count; index++) if (!strcmp(build->modules[index].file, resolved)) module = &build->modules[index];
	free(resolved); if (module) {
		result = js_strdup(ctx, module->name);
		if (result && record_import(ctx, build, base, result)) { js_free(ctx, result); return NULL; }
		return result;
	}
	JS_ThrowReferenceError(ctx, "module '%s' imported by '%s' is not listed in descriptor", name, base); return NULL;
}
static JSModuleDef *record_module(JSContext *ctx, const char *name, void *opaque, JSValueConst attributes)
{
	Build *build = opaque; Module *module, *items; JSModuleDef *definition; JSValue value; uint8_t *source; size_t length;
	(void)attributes;
	if (!strncmp(name, "runtime:", 8)) { definition = runtime_stub(ctx, name); return !definition || record_capability(ctx, build, name) ? NULL : definition; }
	if (!build->closed) {
		items = realloc(build->modules, (build->module_count + 1) * sizeof(*items)); if (!items) return JS_ThrowOutOfMemory(ctx), NULL;
		build->modules = items; module = &items[build->module_count++]; memset(module, 0, sizeof(*module));
		module->name = strdup(name); module->file = strdup(name);
		if (!module->name || !module->file) { return JS_ThrowOutOfMemory(ctx), NULL; }
		source = js_load_file(ctx, &length, module->file);
		if (!source) return JS_ThrowReferenceError(ctx, "cannot read module '%s'", name), NULL;
		JS_SetSourceEvidenceFunc(ctx, visit_source, module);
		value = JS_Eval(ctx, (char *)source, length, module->name,
			JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
		js_free(ctx, source); JS_SetSourceEvidenceFunc(ctx, NULL, NULL);
		if (JS_IsException(value)) return NULL;
		definition = JS_VALUE_GET_PTR(value); JS_FreeValue(ctx, value);
		module->module = definition; module->seen = 1;
		return definition;
	}
	module = find_module(build, name); if (!module) return JS_ThrowReferenceError(ctx, "module '%s' is not listed in descriptor", name), NULL;
	source = js_load_file(ctx, &length, module->file); if (!source) return JS_ThrowReferenceError(ctx, "cannot read module '%s'", name), NULL;
	JS_SetSourceEvidenceFunc(ctx, visit_source, module);
	value = JS_Eval(ctx, (char *)source, length, module->name, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY); js_free(ctx, source);
	JS_SetSourceEvidenceFunc(ctx, NULL, NULL);
	if (JS_IsException(value)) { return NULL; }
	definition = JS_VALUE_GET_PTR(value); JS_FreeValue(ctx, value);
	module->module = definition; module->seen = 1; return definition;
}
static void dump_exception(JSContext *ctx, const char *path)
{
	JSValue exception = JS_GetException(ctx); const char *text = JS_ToCString(ctx, exception);
	fprintf(stderr, "[ajo] [error] %s: %s\n", path, text ? text : "JavaScript exception");
	JS_FreeCString(ctx, text); JS_FreeValue(ctx, exception);
}
static int visit_bytecode(JSContext *ctx, const char *opcode, JSAtom atom,
	int atom_kind, void *opaque)
{
	Module *module = opaque;
	Strings *target;
	if (strings_add(ctx, &module->opcodes, opcode)) return -1;
	if (atom_kind == JS_BYTECODE_ATOM_NONE) return 0;
	target = atom_kind == JS_BYTECODE_ATOM_GLOBAL ?
		&module->globals : &module->properties;
	return record_atom(ctx, target, atom);
}
static int iterator_property(const Strings *properties)
{
	static const char *const names[] = {
		"chunks", "concat", "drop", "every", "filter", "find", "flatMap",
		"forEach", "includes", "join", "map", "reduce", "some", "take",
		"toArray", "windows", "zip", "zipKeyed"
	};
	size_t index;
	for (index = 0; index < sizeof(names) / sizeof(*names); index++)
		if (strings_has(properties, names[index])) return 1;
	return 0;
}
static int scan_uncertainty(JSContext *ctx, Module *module)
{
	if (strings_has(&module->globals, "globalThis") &&
		(strings_merge(ctx, &module->globals, &module->source_globals) ||
		(module->dynamic_global && strings_add(ctx, &module->uncertainty,
		"*:dynamic-global-property")))) return -1;
	if (strings_has(&module->globals, "globalThis") &&
		strings_has(&module->globals, "Reflect") &&
		strings_add(ctx, &module->uncertainty, "*:reflective-global-access")) return -1;
	if (iterator_property(&module->properties) &&
		strings_add(ctx, &module->uncertainty,
			"iterator-helpers:property-receiver")) return -1;
	return 0;
}
typedef struct {
	Strings imports, globals, opcodes, properties, uncertainty;
	int states[AJO_FEATURE_COUNT];
} Scan;
enum { FEATURE_ABSENT, FEATURE_REQUIRED, FEATURE_UNCERTAIN };
static int feature_global(const Build *build, const char *name)
{
	size_t index;
	for (index = 0; index < build->module_count; index++)
		if (strings_has(&build->modules[index].globals, name) ||
			(strings_has(&build->modules[index].globals, "globalThis") &&
			strings_has(&build->modules[index].properties, name))) return 1;
	return 0;
}
static int feature_property(const Build *build, const char *global,
	const char *property)
{
	size_t index;
	for (index = 0; index < build->module_count; index++)
		if (strings_has(&build->modules[index].globals, global) &&
			strings_has(&build->modules[index].properties, property)) return 1;
	return 0;
}
static int uncertainty_blocks(const Strings *uncertainty, const char *feature)
{
	size_t index, length = strlen(feature);
	for (index = 0; index < uncertainty->count; index++)
		if (!strncmp(uncertainty->items[index], "*:", 2) ||
			(!strncmp(uncertainty->items[index], feature, length) &&
			uncertainty->items[index][length] == ':')) return 1;
	return 0;
}
static int collect_scan(JSContext *ctx, Build *build, Scan *scan)
{
	char *normalized;
	size_t import, index;
	int required[AJO_FEATURE_COUNT] = {0};
	int using_opcodes;
	for (index = 0; index < build->module_count; index++) {
		Module *module = &build->modules[index];
		for (import = 0; import < module->source_imports.count; import++) {
			if (!strncmp(module->source_imports.items[import], "runtime:", 8) &&
				record_capability(ctx, build,
					module->source_imports.items[import])) return -1;
			normalized = normalize_module(ctx, module->name,
				module->source_imports.items[import], build);
			if (!normalized) return -1;
			js_free(ctx, normalized);
		}
		if (JS_VisitModuleBytecode(ctx, JS_MKPTR(JS_TAG_MODULE, module->module),
			visit_bytecode, module) < 0 || scan_uncertainty(ctx, module) ||
			strings_merge(ctx, &scan->imports, &module->imports) ||
			strings_merge(ctx, &scan->globals, &module->globals) ||
			strings_merge(ctx, &scan->opcodes, &module->opcodes) ||
			strings_merge(ctx, &scan->properties, &module->properties) ||
			strings_merge(ctx, &scan->uncertainty, &module->uncertainty)) return -1;
		strings_sort(&module->imports); strings_sort(&module->globals);
		strings_sort(&module->opcodes); strings_sort(&module->uncertainty);
	}
	strings_sort(&scan->imports); strings_sort(&scan->globals);
	strings_sort(&scan->opcodes); strings_sort(&scan->properties);
	strings_sort(&scan->uncertainty);
	required[AJO_FEATURE_ATOMICS] = feature_global(build, "Atomics") ||
		feature_global(build, "SharedArrayBuffer");
	required[AJO_FEATURE_ARRAY_FROM_ASYNC] =
		feature_property(build, "Array", "fromAsync");
	using_opcodes = strings_has(&scan->opcodes, "using_dispose_init") ||
		strings_has(&scan->opcodes, "using_dispose") ||
		strings_has(&scan->opcodes, "using_dispose_async") ||
		strings_has(&scan->opcodes, "using_dispose_merge") ||
		strings_has(&scan->opcodes, "using_dispose_end") ||
		strings_has(&scan->opcodes, "using_check");
	required[AJO_FEATURE_DISPOSABLE_STACK] =
		feature_global(build, "DisposableStack") ||
		feature_global(build, "AsyncDisposableStack") || using_opcodes;
	required[AJO_FEATURE_DISPOSAL_SYMBOLS] = using_opcodes ||
		feature_property(build, "Symbol", "dispose") ||
		feature_property(build, "Symbol", "asyncDispose");
	required[AJO_FEATURE_DYNAMIC_CODE] = feature_global(build, "eval") ||
		feature_global(build, "Function") ||
		strings_has(&scan->opcodes, "eval") ||
		strings_has(&scan->opcodes, "apply_eval");
	required[AJO_FEATURE_ITERATOR_HELPERS] = feature_global(build, "Iterator") ||
		feature_global(build, "AsyncIterator");
	required[AJO_FEATURE_WEAK_REF] = feature_global(build, "WeakRef") ||
		feature_global(build, "FinalizationRegistry");
	for (index = 0; index < AJO_FEATURE_COUNT; index++)
		scan->states[index] = required[index] ? FEATURE_REQUIRED :
			uncertainty_blocks(&scan->uncertainty, features[index].name) ?
			FEATURE_UNCERTAIN : FEATURE_ABSENT;
	return 0;
}
static void free_scan(Scan *scan)
{
	strings_free(&scan->imports); strings_free(&scan->globals);
	strings_free(&scan->opcodes); strings_free(&scan->properties);
	strings_free(&scan->uncertainty);
}
static int write_module(JSContext *ctx, Module *module, const char *directory,
	size_t index, int strip_source)
{
	size_t length, path_length = strlen(directory) + 32; uint8_t *bytes; FILE *file;
	int failed, flags = JS_WRITE_OBJ_BYTECODE;
	module->output = malloc(path_length); if (!module->output) return -1; snprintf(module->output, path_length, "%s/chunk-%zu.bin", directory, index);
	if (strip_source) flags |= JS_WRITE_OBJ_STRIP_SOURCE;
	bytes = JS_WriteObject(ctx, &length,
		JS_MKPTR(JS_TAG_MODULE, module->module), flags);
	file = bytes ? fopen(module->output, "wb") : NULL; failed = !bytes || !file;
	if (bytes) { ajo_sha256_hex(bytes, length, module->hash); }
	if (!failed && fwrite(bytes, 1, length, file) != length) { failed = 1; }
	if (file && fclose(file)) { failed = 1; }
	js_free(ctx, bytes);
	if (!failed) { return 0; }
	fprintf(stderr, "[ajo] [error] cannot write %s\n", module->output); unlink(module->output); return -1;
}
static void hash_final(AjoSha256 *sha, char output[65])
{
	static const char hex[] = "0123456789abcdef"; uint8_t digest[32]; size_t index;
	ajo_sha256_final(sha, digest); for (index = 0; index < 32; index++) { output[index * 2] = hex[digest[index] >> 4]; output[index * 2 + 1] = hex[digest[index] & 15]; } output[64] = 0;
}
static int copy_asset(Build *build, const char *source, const char *target, const char *relative)
{
	FILE *input = fopen(source, "rb"), *output = input ? fopen(target, "wb") : NULL; Asset *items; AjoSha256 sha; uint8_t bytes[8192]; size_t count, total = 0; int failed = !output;
	ajo_sha256_init(&sha); while (!failed && (count = fread(bytes, 1, sizeof(bytes), input)) > 0) {
		if (SIZE_MAX - total < count || fwrite(bytes, 1, count, output) != count) failed = 1; else { total += count; ajo_sha256_update(&sha, bytes, count); }
	}
	if (input && ferror(input)) { failed = 1; }
	if (input && fclose(input)) { failed = 1; }
	if (output && fclose(output)) { failed = 1; }
	if (failed) { unlink(target); return fail("cannot copy client asset %s", relative); }
	if (build->asset_count == AJO_ARTIFACT_ITEM_LIMIT) { unlink(target); return fail("too many client assets at %s", relative); }
	items = realloc(build->assets, (build->asset_count + 1) * sizeof(*items)); if (!items) { unlink(target); return -1; }
	build->assets = items; items = &build->assets[build->asset_count++]; items->file = malloc(strlen(relative) + 8);
	if (!items->file) { unlink(target); return -1; } sprintf(items->file, "client/%s", relative); items->size = total; hash_final(&sha, items->hash); return 0;
}
static int copy_client(Build *build, const char *source, const char *target, const char *relative)
{
	DIR *directory = opendir(source); struct dirent *entry; struct stat info; char *from, *to, *child; size_t length; int result = 0;
	if (!directory) return fail("cannot read client directory %s", source);
	while (!result && (entry = readdir(directory))) {
		if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
		length = strlen(source) + strlen(entry->d_name) + 2; from = malloc(length);
		length = strlen(target) + strlen(entry->d_name) + 2; to = malloc(length);
		length = strlen(relative) + strlen(entry->d_name) + 2; child = malloc(length);
		if (!from || !to || !child) result = -1;
		else { snprintf(from, strlen(source) + strlen(entry->d_name) + 2, "%s/%s", source, entry->d_name);
			snprintf(to, strlen(target) + strlen(entry->d_name) + 2, "%s/%s", target, entry->d_name);
			snprintf(child, strlen(relative) + strlen(entry->d_name) + 2, "%s%s%s", relative, *relative ? "/" : "", entry->d_name); }
		if (!result) {
			if (!safe_relative(child) || lstat(from, &info) < 0 || S_ISLNK(info.st_mode)) result = fail("client asset is invalid: %s", entry->d_name);
			else if (S_ISDIR(info.st_mode)) { if (mkdir(to, 0700)) result = fail("cannot create client directory %s", child); else result = copy_client(build, from, to, child); }
			else if (S_ISREG(info.st_mode)) result = copy_asset(build, from, to, child); else result = fail("client asset is not a regular file: %s", child);
		}
		free(from); free(to); free(child);
	}
	if (closedir(directory) && !result) { result = fail("cannot close client directory %s", source); }
	return result;
}
static int json_string(FILE *file, const char *text)
{
	const unsigned char *byte = (const unsigned char *)text; if (fputc('"', file) == EOF) return -1;
	for (; *byte; byte++) if (*byte == '"' || *byte == '\\') { if (fputc('\\', file) == EOF || fputc(*byte, file) == EOF) return -1; }
		else if (*byte < 0x20) { if (fprintf(file, "\\u%04x", *byte) < 0) return -1; } else if (fputc(*byte, file) == EOF) return -1;
	return fputc('"', file) == EOF ? -1 : 0;
}
static int json_strings(FILE *file, const Strings *strings)
{
	size_t index;
	if (fputc('[', file) == EOF) return -1;
	for (index = 0; index < strings->count; index++) {
		if ((index && fputs(", ", file) == EOF) ||
			json_string(file, strings->items[index])) return -1;
	}
	return fputc(']', file) == EOF ? -1 : 0;
}
static int module_pointer_compare(const void *left, const void *right)
{
	const Module *const *first = left, *const *second = right;
	return strcmp((*first)->name, (*second)->name);
}
static int write_scan(const char *path, Build *build)
{
	FILE *file = fopen(path, "wb");
	Module **modules = NULL;
	size_t index;
	int failed = !file;
	if (!failed) {
		modules = malloc(build->module_count * sizeof(*modules));
		if (!modules) failed = 1;
	}
	for (index = 0; !failed && index < build->module_count; index++)
		modules[index] = &build->modules[index];
	if (!failed && build->module_count > 1)
		qsort(modules, build->module_count, sizeof(*modules), module_pointer_compare);
	if (!failed && fputs("{\n\t\"schema\": 1,\n\t\"modules\": [", file) == EOF) failed = 1;
	for (index = 0; !failed && index < build->module_count; index++) {
		Module *module = modules[index];
		if (fputs(index ? ",\n\t\t" : "\n\t\t", file) == EOF ||
			fputs("{ \"name\": ", file) == EOF || json_string(file, module->name) ||
			fputs(", \"imports\": ", file) == EOF || json_strings(file, &module->imports) ||
			fputs(", \"globals\": ", file) == EOF || json_strings(file, &module->globals) ||
			fputs(", \"opcodes\": ", file) == EOF || json_strings(file, &module->opcodes) ||
			fputs(", \"uncertainty\": ", file) == EOF || json_strings(file, &module->uncertainty) ||
			fputs(" }", file) == EOF) failed = 1;
	}
	if (!failed && fputs(build->module_count ? "\n\t]\n}\n" : "]\n}\n", file) == EOF) failed = 1;
	if (file && fclose(file)) failed = 1;
	free(modules);
	if (!failed) return 0;
	fprintf(stderr, "[ajo] [error] cannot write %s\n", path);
	unlink(path);
	return -1;
}
static int hash_file(const char *path, char output[65])
{
	FILE *file = fopen(path, "rb");
	AjoSha256 sha;
	uint8_t bytes[8192];
	size_t count;
	int failed = !file;
	ajo_sha256_init(&sha);
	while (!failed && (count = fread(bytes, 1, sizeof(bytes), file)) > 0)
		ajo_sha256_update(&sha, bytes, count);
	if (file && ferror(file)) failed = 1;
	if (file && fclose(file)) failed = 1;
	if (!failed) hash_final(&sha, output);
	return failed ? fail("cannot hash scan sidecar %s", path) : 0;
}
static int asset_compare(const void *left, const void *right) { return strcmp(((const Asset *)left)->file, ((const Asset *)right)->file); }
static int write_manifest(const char *path, Build *build, const Scan *scan)
{
	FILE *file = fopen(path, "wb"); size_t index; int failed = !file;
#define PUT(text) do { if (!failed && fputs(text, file) == EOF) failed = 1; } while (0)
#define STRING(text) do { if (!failed && json_string(file, text) < 0) failed = 1; } while (0)
	PUT("{\n\t\"schema\": 3,\n\t\"engine\": \""); PUT(AJO_ENGINE_PIN); PUT("\",\n\t\"entry\": "); STRING(build->entry); PUT(",\n\t\"chunks\": [");
	for (index = 0; index < build->module_count; index++) { PUT(index ? ",\n\t\t" : "\n\t\t"); PUT("{ \"name\": "); STRING(build->modules[index].name); PUT(", \"file\": "); STRING(strrchr(build->modules[index].output, '/') + 1); PUT(", \"sha256\": \""); PUT(build->modules[index].hash); PUT("\" }"); }
	PUT("\n\t],\n\t\"capabilities\": ["); for (index = 0; index < build->capability_count; index++) { PUT(index ? ", " : " "); STRING(build->capabilities[index]); } PUT(build->capability_count ? " ],\n" : "],\n");
	PUT("\t\"client\": "); if (!build->client) PUT("null"); else { PUT("{ \"root\": \"client\", \"assets\": ["); for (index = 0; index < build->asset_count; index++) { PUT(index ? ", " : " "); PUT("{ \"file\": "); STRING(build->assets[index].file); if (!failed && fprintf(file, ", \"size\": %zu, \"sha256\": \"%s\" }", build->assets[index].size, build->assets[index].hash) < 0) failed = 1; } PUT(build->asset_count ? " ] }" : "] }"); }
	PUT(",\n\t\"env\": { \"required\": ["); for (index = 0; index < build->required_count; index++) { PUT(index ? ", " : " "); STRING(build->required[index]); } PUT(build->required_count ? " ], \"optional\": [" : "], \"optional\": ["); for (index = 0; index < build->optional_count; index++) { PUT(index ? ", " : " "); STRING(build->optional[index]); } PUT(build->optional_count ? " ] },\n" : "] },\n");
	PUT("\t\"data\": { \"required\": "); PUT(build->data_required ? "true" : "false"); PUT(" },\n");
	PUT("\t\"fs\": { \"roots\": ["); for (index = 0; index < build->fs_root_count; index++) { PUT(index ? ", " : " "); STRING(build->fs_roots[index]); } PUT(build->fs_root_count ? " ] },\n" : "] },\n");
	PUT("\t\"ipc\": { \"pipes\": ["); for (index = 0; index < build->ipc_pipe_count; index++) { PUT(index ? ", " : " "); STRING(build->ipc_pipes[index]); } PUT(build->ipc_pipe_count ? " ] },\n" : "] },\n");
	PUT("\t\"migrations\": ["); for (index = 0; index < build->migration_count; index++) { PUT(index ? ", " : " "); PUT("{ \"name\": "); STRING(build->migrations[index].name); PUT(", \"module\": "); STRING(build->migrations[index].module); PUT(" }"); } PUT(build->migration_count ? " ],\n" : "],\n");
	PUT("\t\"evidence\": {\n\t\t\"schema\": 1,\n\t\t\"imports\": "); if (!failed && json_strings(file, &scan->imports)) failed = 1;
	PUT(",\n\t\t\"globals\": "); if (!failed && json_strings(file, &scan->globals)) failed = 1;
	PUT(",\n\t\t\"opcodes\": "); if (!failed && json_strings(file, &scan->opcodes)) failed = 1;
	PUT(",\n\t\t\"features\": { \"required\": [");
	{
		int first = 1;
		for (index = 0; index < AJO_FEATURE_COUNT; index++) if (scan->states[index] == FEATURE_REQUIRED) { PUT(first ? "" : ", "); STRING(features[index].name); first = 0; }
	}
	PUT("], \"absent\": [");
	{
		int first = 1;
		for (index = 0; index < AJO_FEATURE_COUNT; index++) if (scan->states[index] == FEATURE_ABSENT) { PUT(first ? "" : ", "); STRING(features[index].name); first = 0; }
	}
	PUT("], \"uncertain\": [");
	{
		int first = 1;
		for (index = 0; index < AJO_FEATURE_COUNT; index++) if (scan->states[index] == FEATURE_UNCERTAIN) { PUT(first ? "" : ", "); STRING(features[index].name); first = 0; }
	}
	PUT(" ] },\n\t\t\"uncertainty\": "); if (!failed && json_strings(file, &scan->uncertainty)) failed = 1;
	PUT(",\n\t\t\"sidecar\": { \"file\": \"scan.json\", \"sha256\": \""); PUT(build->scan_hash); PUT("\" }\n\t}\n}\n");
	if (file && fclose(file)) failed = 1;
#undef STRING
#undef PUT
	if (!failed) { return 0; }
	fprintf(stderr, "[ajo] [error] cannot write %s\n", path); unlink(path); return -1;
}
static void remove_tree(const char *path)
{
	DIR *directory = opendir(path); struct dirent *entry; char *child; size_t length; struct stat info;
	if (!directory) { unlink(path); return; }
	while ((entry = readdir(directory))) if (strcmp(entry->d_name, ".") && strcmp(entry->d_name, "..")) {
		length = strlen(path) + strlen(entry->d_name) + 2; child = malloc(length); if (!child) continue; snprintf(child, length, "%s/%s", path, entry->d_name);
		if (!lstat(child, &info) && S_ISDIR(info.st_mode) && !S_ISLNK(info.st_mode)) remove_tree(child); else unlink(child); free(child);
	}
	closedir(directory); rmdir(path);
}
static void free_build(Build *build)
{
	size_t index; free(build->root); free(build->entry); free(build->client);
	for (index = 0; index < build->module_count; index++) {
		free(build->modules[index].name); free(build->modules[index].file);
		free(build->modules[index].output);
		strings_free(&build->modules[index].imports);
		strings_free(&build->modules[index].globals);
		strings_free(&build->modules[index].opcodes);
		strings_free(&build->modules[index].properties);
		strings_free(&build->modules[index].source_globals);
		strings_free(&build->modules[index].source_imports);
		strings_free(&build->modules[index].uncertainty);
	}
	for (index = 0; index < build->capability_count; index++) free(build->capabilities[index]);
	for (index = 0; index < build->required_count; index++) { free(build->required[index]); }
	for (index = 0; index < build->optional_count; index++) { free(build->optional[index]); }
	for (index = 0; index < build->fs_root_count; index++) { free(build->fs_roots[index]); }
	for (index = 0; index < build->ipc_pipe_count; index++) { free(build->ipc_pipes[index]); }
	for (index = 0; index < build->migration_count; index++) { free(build->migrations[index].name); free(build->migrations[index].module); }
	for (index = 0; index < build->asset_count; index++) free(build->assets[index].file);
	free(build->modules); free(build->capabilities); free(build->required); free(build->optional);
	free(build->fs_roots); free(build->ipc_pipes); free(build->migrations); free(build->assets);
}
int main(int argc, char **argv)
{
	JSRuntime *runtime = NULL; JSContext *ctx = NULL; JSValue entry = JS_UNDEFINED; Build build = {0};
	Scan scan = {0};
	Module *entry_module;
	uint8_t *source = NULL; size_t length, index; char *temp = NULL, *manifest = NULL, *scan_path = NULL, *client_source = NULL, *client_target = NULL, *real = NULL; const char *output; int status = 1, created = 0, argument = 1, strip_source = 1, descriptor = 0;
	/* Stripping is the production default (P6.2 A/B: -50% artifact bytes,
	 * -1 MiB private RSS, stacks keep names+lines); --keep-source seals a
	 * debug artifact with embedded source. */
	if (argument < argc && !strcmp(argv[argument], "--strip-source")) {
		strip_source = 1; argument++;
	} else if (argument < argc && !strcmp(argv[argument], "--keep-source")) {
		strip_source = 0; argument++;
	}
	if (argc - argument == 2 && strcmp(argv[argument], "--input"))
		output = argv[argument + 1];
	else if (argc - argument == 4 && !strcmp(argv[argument], "--input") &&
		!strcmp(argv[argument + 2], "--output")) {
		descriptor = 1; output = argv[argument + 3];
	} else {
		fprintf(stderr, "usage: ajoc [--keep-source] <entry.js> <outdir> | ajoc [--keep-source] --input <descriptor.json> --output <outdir>\n");
		return 1;
	}
	runtime = JS_NewRuntime(); ctx = runtime ? JS_NewContext(runtime) : NULL; if (!ctx) { fputs("[ajo] [error] cannot create compiler context\n", stderr); goto done; }
	if (descriptor) { if (parse_descriptor(ctx, argv[argument + 1], &build)) goto descriptor_error; }
	else {
		real = realpath(argv[argument], NULL); build.modules = calloc(1, sizeof(*build.modules));
		if (!real || !build.modules) { fail("cannot read %s", argv[argument]); goto done; }
		build.entry = strdup(real); build.modules[0].name = strdup(real); build.modules[0].file = real; real = NULL; build.module_count = 1;
		if (!build.entry || !build.modules[0].name) goto done;
		/* Legacy mode is the dev/test harness: grant every runtime capability.
		   Sealed production artifacts use the descriptor's explicit authority. */
#define AJO_GRANT(module_name, init, exports) if (record_capability(ctx, &build, module_name)) { goto done; }
		AJO_RUNTIME_MODULES(AJO_GRANT)
#undef AJO_GRANT
	}
	JS_SetModuleLoaderFunc2(runtime, normalize_module, record_module, js_module_check_attributes, &build);
	entry_module = find_module(&build, build.entry);
	source = js_load_file(ctx, &length, entry_module->file); if (!source) { fail("cannot read %s", entry_module->file); goto done; }
	JS_SetSourceEvidenceFunc(ctx, visit_source, entry_module);
	entry = JS_Eval(ctx, (char *)source, length, build.entry, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY); js_free(ctx, source); source = NULL;
	JS_SetSourceEvidenceFunc(ctx, NULL, NULL);
	if (JS_IsException(entry) || JS_ResolveModule(ctx, entry) < 0) { dump_exception(ctx, build.entry); goto done; }
	entry_module = find_module(&build, build.entry); /* record_module reallocs the array during resolution. */
	entry_module->module = JS_VALUE_GET_PTR(entry); entry_module->seen = 1;
	/* Multi-root: listed modules the static graph never imports (route chunks
	   reached only through literal dynamic imports) compile as extra roots.
	   The seal holds — unlisted imports still fail during resolution, and the
	   kit build audits that the staging tree equals the emitted graph. */
	for (index = 0; index < build.module_count; index++) {
		Module *extra = &build.modules[index];
		JSValue value;
		if (extra->seen) { continue; }
		source = js_load_file(ctx, &length, extra->file);
		if (!source) { fail("cannot read %s", extra->file); goto done; }
		JS_SetSourceEvidenceFunc(ctx, visit_source, extra);
		value = JS_Eval(ctx, (char *)source, length, extra->name, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
		js_free(ctx, source); source = NULL;
		JS_SetSourceEvidenceFunc(ctx, NULL, NULL);
		if (JS_IsException(value) || JS_ResolveModule(ctx, value) < 0) {
			JS_FreeValue(ctx, value); dump_exception(ctx, extra->name); goto done;
		}
		extra->module = JS_VALUE_GET_PTR(value); extra->seen = 1;
		JS_FreeValue(ctx, value);
	}
	if (collect_scan(ctx, &build, &scan)) { dump_exception(ctx, build.entry); goto done; }
	if (build.capability_count > 1) qsort(build.capabilities,
		build.capability_count, sizeof(*build.capabilities), compare_string);
	temp = malloc(strlen(output) + 32);
	if (!temp) { goto done; }
	sprintf(temp, "%s.tmp.%ld", output, (long)getpid());
	if (mkdir(temp, 0700)) { fprintf(stderr, "[ajo] [error] cannot create %s: %s\n", temp, strerror(errno)); goto done; } created = 1;
	for (index = 0; index < build.module_count; index++)
		if (write_module(ctx, &build.modules[index], temp, index,
			strip_source)) goto done;
	if (build.client) {
		client_source = resolve_path(build.root, build.client, 1, 1); client_target = malloc(strlen(temp) + 8);
		if (!client_source || !client_target) { goto done; }
		sprintf(client_target, "%s/client", temp);
		if (mkdir(client_target, 0700) || copy_client(&build, client_source, client_target, "")) goto done;
		if (build.asset_count > 1) qsort(build.assets, build.asset_count, sizeof(*build.assets), asset_compare);
	}
	scan_path = malloc(strlen(temp) + 11);
	if (!scan_path) { goto done; }
	sprintf(scan_path, "%s/scan.json", temp);
	if (write_scan(scan_path, &build) || hash_file(scan_path, build.scan_hash)) goto done;
	manifest = malloc(strlen(temp) + 15);
	if (!manifest) { goto done; }
	sprintf(manifest, "%s/manifest.json", temp);
	if (write_manifest(manifest, &build, &scan)) goto done;
	if (rename(temp, output)) { fprintf(stderr, "[ajo] [error] cannot publish %s: %s\n", output, strerror(errno)); goto done; }
	created = 0; status = 0; goto done;
descriptor_error:
	if (JS_HasException(ctx)) dump_exception(ctx, argv[argument + 1]);
done:
	if (created) { remove_tree(temp); }
	free(real); free(client_source); free(client_target); free(manifest); free(scan_path); free(temp);
	if (ctx) { js_free(ctx, source); }
	if (ctx) { JS_FreeValue(ctx, entry); free_scan(&scan); free_build(&build); JS_FreeContext(ctx); }
	if (runtime) { JS_FreeRuntime(runtime); }
	return status;
}
