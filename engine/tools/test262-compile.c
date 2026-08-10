#define _GNU_SOURCE 1
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "quickjs.h"
#include "quickjs-libc.h"
#include "../host/sha256.h"
#include "test262-artifact.h"

/* Reuse NG's frontmatter tokenization and option semantics verbatim. */
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wimplicit-fallthrough"
#define main quickjs_test262_main
#include "run-test262.c"
#undef main
#pragma GCC diagnostic pop

#define AJO_MANIFEST_SCHEMA "ajo-test262-should-pass/v1"
#define AJO_EXCLUSION_SCHEMA "ajo-test262-exclusions/v1"
#define AJO_STAGE_SCHEMA "ajo-test262-stage/v1"

typedef struct {
	char **items;
	size_t count;
} AjoStrings;

typedef struct {
	char *path;
	char *mode;
	char *phase;
	char *type;
	char *features;
	char *includes;
	char *pin;
} AjoRow;

typedef struct {
	char *kind;
	char *name;
	char *reason;
	char *owner;
	char *revisit;
} AjoExclusion;

typedef struct {
	AjoStrings includes;
	AjoStrings features;
	int no_strict;
	int raw;
	int asynchronous;
	int module;
	char *phase;
	char *type;
} AjoMetadata;

typedef struct {
	char *name;
	uint32_t kind;
	uint8_t *bytes;
	size_t length;
	JSModuleDef *module;
	AjoStrings dynamic_imports;
	int dynamic_unknown;
} AjoUnit;

typedef struct {
	JSContext *ctx;
	char *root;
	const char *entry;
	AjoUnit *units;
	size_t count;
	int loader_called;
	int loader_failed;
} AjoCompile;

typedef struct {
	FILE *file;
	AjoSha256 sha;
	int failed;
} AjoWriter;

static int ajo_fail(const char *format, ...)
{
	va_list arguments;
	fputs("[ajo] [error] ", stderr);
	va_start(arguments, format);
	vfprintf(stderr, format, arguments);
	va_end(arguments);
	fputc('\n', stderr);
	return -1;
}

static char *ajo_copy(const char *text)
{
	char *copy = strdup(text);
	if (!copy) ajo_fail("out of memory");
	return copy;
}

static int ajo_strings_add(AjoStrings *strings, const char *text)
{
	char **items;
	if (!*text || strlen(text) > AJO_TEST262_STRING_LIMIT)
		return ajo_fail("metadata item is empty or too long");
	if (strings->count == AJO_TEST262_ITEM_LIMIT)
		return ajo_fail("too many metadata items");
	items = realloc(strings->items, (strings->count + 1) * sizeof(*items));
	if (!items) return ajo_fail("out of memory");
	strings->items = items;
	items[strings->count] = ajo_copy(text);
	if (!items[strings->count]) return -1;
	strings->count++;
	return 0;
}

static int ajo_strings_has(const AjoStrings *strings, const char *text)
{
	size_t index;
	for (index = 0; index < strings->count; index++)
		if (!strcmp(strings->items[index], text)) return 1;
	return 0;
}

static void ajo_strings_free(AjoStrings *strings)
{
	size_t index;
	for (index = 0; index < strings->count; index++) free(strings->items[index]);
	free(strings->items);
	memset(strings, 0, sizeof(*strings));
}

static char *ajo_strings_join(const AjoStrings *strings)
{
	size_t index, length = strings->count ? 1 : 2;
	char *joined, *next;
	if (!strings->count) return ajo_copy("-");
	for (index = 0; index < strings->count; index++)
		length += strlen(strings->items[index]) + (index != 0);
	joined = malloc(length);
	if (!joined) return NULL;
	next = joined;
	for (index = 0; index < strings->count; index++) {
		if (index) *next++ = ',';
		memcpy(next, strings->items[index], strlen(strings->items[index]));
		next += strlen(strings->items[index]);
	}
	*next = 0;
	return joined;
}

static int ajo_safe_relative(const char *path)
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

static char *ajo_file_path(const char *root, const char *name)
{
	char *joined, *resolved;
	size_t root_length = strlen(root), length;
	struct stat info;
	if (!ajo_safe_relative(name)) return NULL;
	length = root_length + strlen(name) + 2;
	joined = malloc(length);
	if (!joined) return NULL;
	snprintf(joined, length, "%s/%s", root, name);
	resolved = realpath(joined, NULL);
	free(joined);
	if (!resolved || strncmp(resolved, root, root_length) ||
		(resolved[root_length] && resolved[root_length] != '/') ||
		stat(resolved, &info) < 0 || !S_ISREG(info.st_mode)) {
		free(resolved);
		return NULL;
	}
	return resolved;
}

static char *ajo_read_file(const char *path, size_t *length)
{
	FILE *file = fopen(path, "rb");
	char *bytes = NULL;
	long size;
	if (!file || fseek(file, 0, SEEK_END) || (size = ftell(file)) < 0 ||
		(unsigned long)size > AJO_TEST262_ARTIFACT_LIMIT ||
		fseek(file, 0, SEEK_SET)) goto done;
	bytes = malloc((size_t)size + 1);
	if (!bytes || fread(bytes, 1, (size_t)size, file) != (size_t)size) {
		free(bytes);
		bytes = NULL;
		goto done;
	}
	bytes[size] = 0;
	*length = (size_t)size;
done:
	if (file && fclose(file)) {
		free(bytes);
		bytes = NULL;
	}
	return bytes;
}

static char *ajo_scalar(char *description, const char *tag)
{
	char *value;
	int state;
	value = find_tag(description, tag, &state);
	if (!value) return NULL;
	while (*value == ' ' || *value == '\t') value++;
	return strdup_len(value, strcspn(value, " \t\r\n"));
}

static int ajo_options(char *description, const char *tag, AjoStrings *strings)
{
	char *cursor, *option;
	int state;
	cursor = find_tag(description, tag, &state);
	if (!cursor) return 0;
	while ((option = get_option(&cursor, &state))) {
		int failed = ajo_strings_add(strings, option);
		free(option);
		if (failed) return -1;
	}
	return 0;
}

static void ajo_metadata_free(AjoMetadata *metadata)
{
	ajo_strings_free(&metadata->includes);
	ajo_strings_free(&metadata->features);
	free(metadata->phase);
	free(metadata->type);
	memset(metadata, 0, sizeof(*metadata));
}

static int ajo_metadata(const char *path, const char *source, AjoMetadata *metadata)
{
	AjoStrings flags = {0}, declared = {0};
	char *description = extract_desc(source), *negative;
	size_t index;
	int result = -1;
	if (!description) return ajo_fail("%s has no test262 frontmatter", path);
	if (ajo_strings_add(&metadata->includes, "sta.js") ||
		ajo_strings_add(&metadata->includes, "assert.js") ||
		ajo_options(description, "includes:", &declared) ||
		ajo_options(description, "flags:", &flags) ||
		ajo_options(description, "features:", &metadata->features)) goto done;
	for (index = 0; index < declared.count; index++)
		if (ajo_strings_add(&metadata->includes, declared.items[index])) goto done;
	for (index = 0; index < flags.count; index++) {
		const char *flag = flags.items[index];
		if (!strcmp(flag, "noStrict")) metadata->no_strict = 1;
		else if (!strcmp(flag, "raw")) metadata->raw = 1;
		else if (!strcmp(flag, "async")) metadata->asynchronous = 1;
		else if (!strcmp(flag, "module")) metadata->module = 1;
	}
	if (metadata->asynchronous &&
		ajo_strings_add(&metadata->includes, "doneprintHandle.js")) goto done;
	negative = find_tag(description, "negative:", &(int){0});
	if (negative) {
		metadata->phase = ajo_scalar(negative, "phase:");
		metadata->type = ajo_scalar(negative, "type:");
		if (!metadata->phase || !*metadata->phase || !metadata->type ||
			!*metadata->type) {
			ajo_fail("%s has incomplete negative metadata", path);
			goto done;
		}
	} else {
		metadata->phase = ajo_copy("positive");
		metadata->type = ajo_copy("-");
		if (!metadata->phase || !metadata->type) goto done;
	}
	result = 0;
done:
	ajo_strings_free(&declared);
	ajo_strings_free(&flags);
	free(description);
	if (result) ajo_metadata_free(metadata);
	return result;
}

static int ajo_split(char *line, char **fields, size_t count)
{
	size_t index;
	char *next = line;
	for (index = 0; index < count; index++) {
		fields[index] = next;
		next = strchr(next, '\t');
		if (index + 1 == count) return next ? -1 : 0;
		if (!next) return -1;
		*next++ = 0;
	}
	return -1;
}

static void ajo_row_free(AjoRow *row)
{
	free(row->path);
	free(row->mode);
	free(row->phase);
	free(row->type);
	free(row->features);
	free(row->includes);
	free(row->pin);
	memset(row, 0, sizeof(*row));
}

static void ajo_rows_free(AjoRow *rows, size_t count)
{
	size_t index;
	for (index = 0; index < count; index++) ajo_row_free(&rows[index]);
	free(rows);
}

static int ajo_load_rows(const char *path, AjoRow **output, size_t *count)
{
	static const char header[] = AJO_MANIFEST_SCHEMA
		"\tpath\tmode\tphase\ttype\tfeatures\tincludes\tsource_pin";
	FILE *file = fopen(path, "rb");
	char *line = NULL, *fields[8];
	size_t capacity = 0, length = 0, line_number = 0, index;
	ssize_t got;
	AjoRow *rows = NULL;
	int result = -1;
	*output = NULL;
	*count = 0;
	if (!file) return ajo_fail("cannot read manifest %s", path);
	while ((got = getline(&line, &capacity, file)) >= 0) {
		line_number++;
		if (got && line[got - 1] == '\n') line[--got] = 0;
		if (got && line[got - 1] == '\r') goto invalid;
		if (line_number == 1) {
			if (strcmp(line, header)) goto invalid;
			continue;
		}
		if (!*line || ajo_split(line, fields, 8) ||
			strcmp(fields[0], AJO_MANIFEST_SCHEMA)) goto invalid;
		for (index = 0; index < 8; index++) if (!*fields[index]) goto invalid;
		rows = realloc(rows, (length + 1) * sizeof(*rows));
		if (!rows) { ajo_fail("out of memory"); goto done; }
		memset(&rows[length], 0, sizeof(rows[length]));
		rows[length] = (AjoRow){
			.path = ajo_copy(fields[1]), .mode = ajo_copy(fields[2]),
			.phase = ajo_copy(fields[3]), .type = ajo_copy(fields[4]),
			.features = ajo_copy(fields[5]), .includes = ajo_copy(fields[6]),
			.pin = ajo_copy(fields[7]),
		};
		if (!rows[length].path || !rows[length].mode || !rows[length].phase ||
			!rows[length].type || !rows[length].features ||
			!rows[length].includes || !rows[length].pin) goto done;
		for (index = 0; index < length; index++)
			if (!strcmp(rows[index].path, rows[length].path) &&
				!strcmp(rows[index].mode, rows[length].mode)) {
				ajo_fail("duplicate manifest execution %s (%s)",
					rows[length].path, rows[length].mode);
				goto done;
			}
		length++;
	}
	if (ferror(file)) { ajo_fail("cannot read manifest %s", path); goto done; }
	if (!line_number || !length) {
		ajo_fail("manifest %s has no executions", path);
		goto done;
	}
	*output = rows;
	*count = length;
	rows = NULL;
	length = 0;
	result = 0;
	goto done;
invalid:
	ajo_fail("manifest %s has invalid line %zu", path, line_number);
done:
	free(line);
	if (file && fclose(file) && !result) result = ajo_fail("cannot close manifest %s", path);
	ajo_rows_free(rows, length);
	return result;
}

static void ajo_exclusions_free(AjoExclusion *items, size_t count)
{
	size_t index;
	for (index = 0; index < count; index++) {
		free(items[index].kind);
		free(items[index].name);
		free(items[index].reason);
		free(items[index].owner);
		free(items[index].revisit);
	}
	free(items);
}

static int ajo_load_exclusions(const char *path, AjoExclusion **output,
	size_t *count)
{
	static const char header[] = AJO_EXCLUSION_SCHEMA
		"\tkind\tname\treason\towner\trevisit";
	FILE *file = fopen(path, "rb");
	char *line = NULL, *fields[6];
	size_t capacity = 0, length = 0, line_number = 0, index;
	ssize_t got;
	AjoExclusion *items = NULL;
	int result = -1;
	*output = NULL;
	*count = 0;
	if (!file) return ajo_fail("cannot read exclusions %s", path);
	while ((got = getline(&line, &capacity, file)) >= 0) {
		line_number++;
		if (got && line[got - 1] == '\n') line[--got] = 0;
		if (got && line[got - 1] == '\r') goto invalid;
		if (line_number == 1) {
			if (strcmp(line, header)) goto invalid;
			continue;
		}
		if (!*line || ajo_split(line, fields, 6) ||
			strcmp(fields[0], AJO_EXCLUSION_SCHEMA) ||
			(strcmp(fields[1], "path") && strcmp(fields[1], "feature")))
			goto invalid;
		for (index = 0; index < 6; index++) if (!*fields[index]) goto invalid;
		items = realloc(items, (length + 1) * sizeof(*items));
		if (!items) { ajo_fail("out of memory"); goto done; }
		items[length] = (AjoExclusion){
			.kind = ajo_copy(fields[1]), .name = ajo_copy(fields[2]),
			.reason = ajo_copy(fields[3]), .owner = ajo_copy(fields[4]),
			.revisit = ajo_copy(fields[5]),
		};
		if (!items[length].kind || !items[length].name || !items[length].reason ||
			!items[length].owner || !items[length].revisit) goto done;
		for (index = 0; index < length; index++)
			if (!strcmp(items[index].kind, items[length].kind) &&
				!strcmp(items[index].name, items[length].name)) {
				ajo_fail("duplicate exclusion %s '%s'", items[length].kind,
					items[length].name);
				goto done;
			}
		length++;
	}
	if (ferror(file)) { ajo_fail("cannot read exclusions %s", path); goto done; }
	if (!line_number) { ajo_fail("exclusions %s is empty", path); goto done; }
	*output = items;
	*count = length;
	items = NULL;
	length = 0;
	result = 0;
	goto done;
invalid:
	ajo_fail("exclusions %s has invalid line %zu", path, line_number);
done:
	free(line);
	if (file && fclose(file) && !result) result = ajo_fail("cannot close exclusions %s", path);
	ajo_exclusions_free(items, length);
	return result;
}

static int ajo_path_excluded(const char *path, const char *name)
{
	size_t length = strlen(name);
	if (length && name[length - 1] == '/') return !strncmp(path, name, length);
	return !strcmp(path, name);
}

static int ajo_excluded(const AjoRow *row, const AjoMetadata *metadata,
	const AjoExclusion *items, size_t count)
{
	size_t index;
	for (index = 0; index < count; index++) {
		if (!strcmp(items[index].kind, "path") &&
			ajo_path_excluded(row->path, items[index].name))
			return ajo_fail("manifest admits excluded path %s", row->path);
		if (!strcmp(items[index].kind, "feature") &&
			ajo_strings_has(&metadata->features, items[index].name))
			return ajo_fail("manifest admits excluded feature %s through %s",
				items[index].name, row->path);
	}
	return 0;
}

static int ajo_validate_row(const AjoRow *row, const AjoMetadata *metadata,
	const AjoExclusion *exclusions, size_t exclusion_count, const char *pin)
{
	char *features = ajo_strings_join(&metadata->features);
	char *includes = ajo_strings_join(&metadata->includes);
	int valid = 0;
	if (!features || !includes) goto done;
	if (!ajo_safe_relative(row->path) || strncmp(row->path, "test/", 5))
		ajo_fail("manifest path is invalid: %s", row->path);
	else if (strcmp(row->pin, pin))
		ajo_fail("manifest source pin differs at %s", row->path);
	else if (metadata->no_strict || metadata->raw)
		ajo_fail("manifest admits noStrict/raw execution %s", row->path);
	else if (metadata->module ? strcmp(row->mode, "module") : strcmp(row->mode, "strict"))
		ajo_fail("manifest mode disagrees with metadata for %s", row->path);
	else if (strcmp(metadata->phase, "positive") && strcmp(metadata->phase, "runtime"))
		ajo_fail("manifest admits compiler-phase negative %s", row->path);
	else if (strcmp(row->phase, metadata->phase) || strcmp(row->type, metadata->type))
		ajo_fail("manifest negative metadata disagrees for %s", row->path);
	else if (strcmp(row->features, features))
		ajo_fail("manifest feature metadata disagrees for %s", row->path);
	else if (strcmp(row->includes, includes))
		ajo_fail("manifest include metadata disagrees for %s", row->path);
	else if (ajo_excluded(row, metadata, exclusions, exclusion_count)) {}
	else valid = 1;
done:
	free(features);
	free(includes);
	return valid ? 0 : -1;
}

static int ajo_record_atom(JSContext *ctx, AjoStrings *strings, JSAtom atom)
{
	const char *text;
	size_t length;
	int result;
	text = JS_AtomToCStringLen(ctx, &length, atom);
	if (!text) return -1;
	result = !length || length > AJO_TEST262_STRING_LIMIT ||
		memchr(text, 0, length) ? -1 : ajo_strings_add(strings, text);
	JS_FreeCString(ctx, text);
	return result;
}

static int ajo_source_evidence(JSContext *ctx, int kind, JSAtom atom,
	void *opaque)
{
	AjoUnit *unit = opaque;
	if (kind != JS_SOURCE_EVIDENCE_DYNAMIC_IMPORT) return 0;
	if (atom == JS_ATOM_NULL) {
		unit->dynamic_unknown = 1;
		return 0;
	}
	return ajo_record_atom(ctx, &unit->dynamic_imports, atom);
}

static AjoUnit *ajo_unit(AjoCompile *compile, const char *name)
{
	size_t index;
	for (index = 0; index < compile->count; index++)
		if (!strcmp(compile->units[index].name, name)) return &compile->units[index];
	return NULL;
}

static AjoUnit *ajo_unit_add(AjoCompile *compile, const char *name,
	uint32_t kind)
{
	if (compile->count == AJO_TEST262_ITEM_LIMIT) {
		JS_ThrowInternalError(compile->ctx, "too many compiled test units");
		return NULL;
	}
	if (!compile->units) {
		compile->units = calloc(AJO_TEST262_ITEM_LIMIT, sizeof(*compile->units));
		if (!compile->units) {
			JS_ThrowOutOfMemory(compile->ctx);
			return NULL;
		}
	}
	compile->units[compile->count].name = ajo_copy(name);
	if (!compile->units[compile->count].name) {
		JS_ThrowOutOfMemory(compile->ctx);
		return NULL;
	}
	compile->units[compile->count].kind = kind;
	return &compile->units[compile->count++];
}

static char *ajo_module_name(AjoCompile *compile, const char *base,
	const char *name)
{
	char *candidate, *joined, *path, *relative;
	const char *slash;
	size_t length, root_length = strlen(compile->root);
	struct stat info;
	if (*name == '/' || strchr(name, '\\')) return NULL;
	if (!strncmp(name, "./", 2) || !strncmp(name, "../", 3)) {
		slash = strrchr(base, '/');
		if (!slash) return NULL;
		length = (size_t)(slash - base) + strlen(name) + 2;
		candidate = malloc(length);
		if (!candidate) return NULL;
		snprintf(candidate, length, "%.*s/%s", (int)(slash - base), base, name);
	} else if (!strchr(name, '/')) {
		slash = strrchr(compile->entry, '/');
		if (!slash) return NULL;
		length = (size_t)(slash - compile->entry) + strlen(name) + 2;
		candidate = malloc(length);
		if (!candidate) return NULL;
		snprintf(candidate, length, "%.*s/%s", (int)(slash - compile->entry),
			compile->entry, name);
	} else {
		candidate = ajo_copy(name);
		if (!candidate) return NULL;
	}
	length = root_length + strlen(candidate) + 2;
	joined = malloc(length);
	if (!joined) { free(candidate); return NULL; }
	snprintf(joined, length, "%s/%s", compile->root, candidate);
	free(candidate);
	path = realpath(joined, NULL);
	free(joined);
	if (!path || strncmp(path, compile->root, root_length) ||
		path[root_length] != '/' || stat(path, &info) || !S_ISREG(info.st_mode)) {
		free(path);
		return NULL;
	}
	relative = ajo_copy(path + root_length + 1);
	free(path);
	return relative;
}

static JSModuleDef *ajo_compile_module(AjoCompile *compile, const char *name)
{
	/* The context owns the compiled module; units cache borrowed pointers. */
	AjoUnit *unit = ajo_unit(compile, name);
	JSValue value;
	char *path, *source;
	size_t length;
	if (unit) return unit->module;
	path = ajo_file_path(compile->root, name);
	if (!path) {
		JS_ThrowReferenceError(compile->ctx, "cannot read module '%s'", name);
		return NULL;
	}
	source = ajo_read_file(path, &length);
	free(path);
	if (!source) {
		JS_ThrowReferenceError(compile->ctx, "cannot read module '%s'", name);
		return NULL;
	}
	unit = ajo_unit_add(compile, name, AJO_TEST262_UNIT_MODULE);
	if (!unit) { free(source); return NULL; }
	JS_SetSourceEvidenceFunc(compile->ctx, ajo_source_evidence, unit);
	value = JS_Eval(compile->ctx, source, length, name,
		JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
	JS_SetSourceEvidenceFunc(compile->ctx, NULL, NULL);
	free(source);
	if (JS_IsException(value)) return NULL;
	unit->module = JS_VALUE_GET_PTR(value);
	JS_FreeValue(compile->ctx, value);
	return unit->module;
}

static JSModuleDef *ajo_module_loader(JSContext *ctx, const char *name,
	void *opaque, JSValueConst attributes)
{
	/* Returns a context-owned module borrowed from the compilation graph. */
	AjoCompile *compile = opaque;
	char *normalized;
	JSModuleDef *module;
	(void)attributes; /* JS_SetModuleLoaderFunc2 validates attributes first. */
	compile->loader_called = 1;
	normalized = ajo_module_name(compile, compile->entry, name);
	if (!normalized) {
		compile->loader_failed = 1;
		JS_ThrowReferenceError(ctx, "cannot resolve module '%s'", name);
		return NULL;
	}
	module = ajo_compile_module(compile, normalized);
	if (!module) compile->loader_failed = 1;
	free(normalized);
	return module;
}

static int ajo_serialize_value(AjoCompile *compile, AjoUnit *unit,
	JSValueConst value)
{
	/* Borrows value; the unit owns the returned byte buffer. */
	unit->bytes = JS_WriteObject(compile->ctx, &unit->length, value,
		JS_WRITE_OBJ_BYTECODE);
	if (!unit->bytes || unit->length > AJO_TEST262_ARTIFACT_LIMIT)
		return ajo_fail("cannot serialize test unit %s", unit->name);
	return 0;
}

static int ajo_compile_script(AjoCompile *compile, const char *name,
	const char *source, size_t length, int strict, uint32_t kind)
{
	AjoUnit *unit = ajo_unit_add(compile, name, kind);
	JSValue value;
	int flags = JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY;
	if (!unit) return -1;
	if (strict) flags |= JS_EVAL_FLAG_STRICT;
	JS_SetSourceEvidenceFunc(compile->ctx, ajo_source_evidence, unit);
	value = JS_Eval(compile->ctx, source, length, name, flags);
	JS_SetSourceEvidenceFunc(compile->ctx, NULL, NULL);
	if (JS_IsException(value)) return -1;
	if (ajo_serialize_value(compile, unit, value)) {
		JS_FreeValue(compile->ctx, value);
		return -1;
	}
	JS_FreeValue(compile->ctx, value);
	return 0;
}

static int ajo_compile_dynamic_modules(AjoCompile *compile)
{
	AjoUnit *unit;
	char *normalized;
	size_t index, import;
	for (index = 0; index < compile->count; index++) {
		unit = &compile->units[index];
		if (unit->dynamic_unknown)
			return ajo_fail("%s uses a non-constant dynamic import", unit->name);
		for (import = 0; import < unit->dynamic_imports.count; import++) {
			normalized = ajo_module_name(compile, unit->name,
				unit->dynamic_imports.items[import]);
			if (!normalized)
				return ajo_fail("cannot resolve dynamic import '%s' from %s",
					unit->dynamic_imports.items[import], unit->name);
			if (!ajo_compile_module(compile, normalized)) {
				free(normalized);
				return JS_HasException(compile->ctx) ? -1 :
					ajo_fail("cannot compile dynamic module from %s", unit->name);
			}
			{
				AjoUnit *dynamic = ajo_unit(compile, normalized);
				JSValue module_value = JS_MKPTR(JS_TAG_MODULE, dynamic->module);
				if (JS_ResolveModule(compile->ctx, module_value) < 0) {
					free(normalized);
					return JS_HasException(compile->ctx) ? -1 :
						ajo_fail("cannot resolve dynamic module from %s", unit->name);
				}
			}
			free(normalized);
		}
	}
	return 0;
}

static int ajo_serialize_modules(AjoCompile *compile)
{
	size_t index;
	for (index = 0; index < compile->count; index++) {
		AjoUnit *unit = &compile->units[index];
		if (unit->kind == AJO_TEST262_UNIT_MODULE &&
			ajo_serialize_value(compile, unit,
				JS_MKPTR(JS_TAG_MODULE, unit->module))) return -1;
	}
	return 0;
}

static int ajo_compile_graph(AjoCompile *compile, const char *entry)
{
	AjoUnit *unit;
	JSValue entry_value;
	unit = ajo_unit_add(compile, entry, AJO_TEST262_UNIT_MODULE);
	if (!unit) return -1;
	{
		char *path = ajo_file_path(compile->root, entry);
		char *source;
		size_t length;
		if (!path || !(source = ajo_read_file(path, &length))) {
			free(path);
			return ajo_fail("cannot read test %s", entry);
		}
		free(path);
		JS_SetSourceEvidenceFunc(compile->ctx, ajo_source_evidence, unit);
		entry_value = JS_Eval(compile->ctx, source, length, entry,
			JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
		JS_SetSourceEvidenceFunc(compile->ctx, NULL, NULL);
		free(source);
	}
	if (JS_IsException(entry_value)) return -1;
	unit->module = JS_VALUE_GET_PTR(entry_value);
	if (JS_ResolveModule(compile->ctx, entry_value) < 0) {
		JS_FreeValue(compile->ctx, entry_value);
		return JS_HasException(compile->ctx) ? -1 :
			ajo_fail("cannot resolve module graph for %s", entry);
	}
	if (ajo_compile_dynamic_modules(compile) || ajo_serialize_modules(compile)) {
		JS_FreeValue(compile->ctx, entry_value);
		return -1;
	}
	JS_FreeValue(compile->ctx, entry_value);
	return 0;
}

static void ajo_compile_free(AjoCompile *compile)
{
	size_t index;
	for (index = 0; index < compile->count; index++) {
		free(compile->units[index].name);
		if (compile->ctx) js_free(compile->ctx, compile->units[index].bytes);
		ajo_strings_free(&compile->units[index].dynamic_imports);
	}
	free(compile->units);
	free(compile->root);
	memset(compile, 0, sizeof(*compile));
}

static void ajo_dump_exception(JSContext *ctx, const char *path)
{
	/* Consumes and reports the context's pending exception. */
	JSValue exception = JS_GetException(ctx);
	const char *text = JS_ToCString(ctx, exception);
	ajo_fail("%s: %s", path, text ? text : "JavaScript exception");
	JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, exception);
}

static void ajo_writer_bytes(AjoWriter *writer, const void *bytes, size_t length)
{
	if (writer->failed) return;
	if (fwrite(bytes, 1, length, writer->file) != length) {
		writer->failed = 1;
		return;
	}
	ajo_sha256_update(&writer->sha, bytes, length);
}

static void ajo_writer_u32(AjoWriter *writer, uint32_t value)
{
	uint8_t bytes[4] = {
		(uint8_t)value, (uint8_t)(value >> 8),
		(uint8_t)(value >> 16), (uint8_t)(value >> 24),
	};
	ajo_writer_bytes(writer, bytes, sizeof(bytes));
}

static void ajo_writer_string(AjoWriter *writer, const char *text)
{
	size_t length = strlen(text);
	if (length > UINT32_MAX) { writer->failed = 1; return; }
	ajo_writer_u32(writer, (uint32_t)length);
	ajo_writer_bytes(writer, text, length);
}

static int ajo_write_artifact(const char *directory, const AjoRow *row,
	const AjoMetadata *metadata, const AjoCompile *compile, char output[70])
{
	AjoWriter writer = {0};
	char temp[PATH_MAX], target[PATH_MAX], hash[65];
	uint8_t digest[32];
	size_t index;
	static const char hex[] = "0123456789abcdef";
	if (snprintf(temp, sizeof(temp), "%s/artifact.%ld.tmp", directory,
		(long)getpid()) >= (int)sizeof(temp)) return ajo_fail("artifact path is too long");
	writer.file = fopen(temp, "wb");
	if (!writer.file) return ajo_fail("cannot create artifact for %s", row->path);
	ajo_sha256_init(&writer.sha);
	ajo_writer_bytes(&writer, AJO_TEST262_ARTIFACT_MAGIC,
		AJO_TEST262_ARTIFACT_MAGIC_SIZE);
	ajo_writer_u32(&writer, AJO_TEST262_ARTIFACT_VERSION);
	ajo_writer_u32(&writer, !strcmp(row->mode, "module") ?
		AJO_TEST262_MODE_MODULE : AJO_TEST262_MODE_STRICT);
	ajo_writer_u32(&writer, !strcmp(row->phase, "runtime") ?
		AJO_TEST262_PHASE_RUNTIME : AJO_TEST262_PHASE_POSITIVE);
	ajo_writer_u32(&writer, metadata->asynchronous != 0);
	ajo_writer_u32(&writer, (uint32_t)compile->count);
	ajo_writer_string(&writer, row->path);
	ajo_writer_string(&writer, row->type);
	ajo_writer_string(&writer, row->pin);
	for (index = 0; index < compile->count; index++) {
		const AjoUnit *unit = &compile->units[index];
		if (unit->length > UINT32_MAX) { writer.failed = 1; break; }
		ajo_writer_u32(&writer, unit->kind);
		ajo_writer_string(&writer, unit->name);
		ajo_writer_u32(&writer, (uint32_t)unit->length);
		ajo_writer_bytes(&writer, unit->bytes, unit->length);
	}
	if (fflush(writer.file) || fclose(writer.file)) writer.failed = 1;
	writer.file = NULL;
	if (writer.failed) {
		unlink(temp);
		return ajo_fail("cannot write artifact for %s", row->path);
	}
	ajo_sha256_final(&writer.sha, digest);
	for (index = 0; index < 32; index++) {
		hash[index * 2] = hex[digest[index] >> 4];
		hash[index * 2 + 1] = hex[digest[index] & 15];
	}
	hash[64] = 0;
	if (snprintf(output, 70, "%s.t262", hash) != 69 ||
		snprintf(target, sizeof(target), "%s/%s", directory, output) >=
			(int)sizeof(target)) {
		unlink(temp);
		return ajo_fail("artifact path is too long");
	}
	if (rename(temp, target)) {
		unlink(temp);
		return ajo_fail("cannot publish artifact for %s: %s", row->path,
			strerror(errno));
	}
	return 0;
}

static int ajo_compile_row(const char *root, const AjoRow *row,
	const AjoMetadata *metadata, const char *artifacts, char output[70])
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL;
	AjoCompile compile = {0};
	char *path = NULL, *source = NULL, *include_path = NULL, *include_source = NULL;
	size_t source_length, include_length, index;
	int result = -1;
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContext(runtime) : NULL;
	if (!ctx) { ajo_fail("cannot create compiler context"); goto done; }
	compile.ctx = ctx;
	compile.root = realpath(root, NULL);
	compile.entry = row->path;
	if (!compile.root) { ajo_fail("cannot resolve test262 root %s", root); goto done; }
	JS_SetModuleLoaderFunc2(runtime, NULL, ajo_module_loader,
		js_module_check_attributes, &compile);
	for (index = 0; index < metadata->includes.count; index++) {
		size_t length = strlen(metadata->includes.items[index]) + 9;
		char *name = malloc(length);
		if (!name) goto done;
		snprintf(name, length, "harness/%s", metadata->includes.items[index]);
		include_path = ajo_file_path(compile.root, name);
		include_source = include_path ? ajo_read_file(include_path, &include_length) : NULL;
		if (!include_source || ajo_compile_script(&compile, name, include_source,
			include_length, 0, AJO_TEST262_UNIT_HARNESS)) {
			if (JS_HasException(ctx)) ajo_dump_exception(ctx, name);
			else ajo_fail("cannot compile harness include %s", name);
			free(name);
			goto done;
		}
		free(name);
		free(include_path); include_path = NULL;
		free(include_source); include_source = NULL;
	}
	path = ajo_file_path(compile.root, row->path);
	source = path ? ajo_read_file(path, &source_length) : NULL;
	if (!source) { ajo_fail("cannot read test %s", row->path); goto done; }
	if (!strcmp(row->mode, "module")) {
		free(source); source = NULL;
		if (ajo_compile_graph(&compile, row->path)) {
			if (JS_HasException(ctx)) ajo_dump_exception(ctx, row->path);
			goto done;
		}
	} else if (ajo_compile_script(&compile, row->path, source, source_length, 1,
		AJO_TEST262_UNIT_SCRIPT)) {
		if (JS_HasException(ctx)) ajo_dump_exception(ctx, row->path);
		goto done;
	} else if (ajo_compile_dynamic_modules(&compile) ||
		ajo_serialize_modules(&compile)) {
		if (JS_HasException(ctx)) ajo_dump_exception(ctx, row->path);
		goto done;
	}
	if (ajo_write_artifact(artifacts, row, metadata, &compile, output)) goto done;
	result = 0;
done:
	free(path);
	free(source);
	free(include_path);
	free(include_source);
	ajo_compile_free(&compile);
	if (ctx) JS_FreeContext(ctx);
	if (runtime) JS_FreeRuntime(runtime);
	return result;
}

static int ajo_remove_tree(const char *path)
{
	DIR *directory = opendir(path);
	struct dirent *entry;
	char *child;
	struct stat info;
	size_t length;
	int failed = 0;
	if (!directory) return unlink(path);
	while ((entry = readdir(directory))) {
		if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
		length = strlen(path) + strlen(entry->d_name) + 2;
		child = malloc(length);
		if (!child) { failed = 1; break; }
		snprintf(child, length, "%s/%s", path, entry->d_name);
		if (lstat(child, &info) || (S_ISDIR(info.st_mode) ?
			ajo_remove_tree(child) : unlink(child))) failed = 1;
		free(child);
		if (failed) break;
	}
	if (closedir(directory)) failed = 1;
	if (!failed && rmdir(path)) failed = 1;
	return failed ? -1 : 0;
}

static int ajo_compile_manifest(const char *root, const char *manifest,
	const char *exclusion_path, const char *output)
{
	AjoRow *rows = NULL;
	AjoExclusion *exclusions = NULL;
	size_t row_count = 0, exclusion_count = 0, index;
	char *temporary = NULL, *artifacts = NULL, *stage_path = NULL;
	FILE *stage = NULL;
	struct stat info;
	int created = 0, result = -1;
	if (stat(output, &info) == 0 || errno != ENOENT)
		return ajo_fail("staging output already exists: %s", output);
	if (ajo_load_rows(manifest, &rows, &row_count) ||
		ajo_load_exclusions(exclusion_path, &exclusions, &exclusion_count)) goto done;
	temporary = malloc(strlen(output) + 32);
	artifacts = malloc(strlen(output) + 48);
	stage_path = malloc(strlen(output) + 48);
	if (!temporary || !artifacts || !stage_path) goto done;
	sprintf(temporary, "%s.tmp.%ld", output, (long)getpid());
	sprintf(artifacts, "%s/artifacts", temporary);
	sprintf(stage_path, "%s/stage.tsv", temporary);
	if (mkdir(temporary, 0700)) {
		ajo_fail("cannot create staging output %s", temporary);
		goto done;
	}
	created = 1;
	if (mkdir(artifacts, 0700)) {
		ajo_fail("cannot create artifact directory %s", artifacts);
		goto done;
	}
	stage = fopen(stage_path, "wb");
	if (!stage || fprintf(stage, AJO_STAGE_SCHEMA
		"\tpath\tmode\tartifact\n") < 0) {
		ajo_fail("cannot create stage manifest %s", stage_path);
		goto done;
	}
	for (index = 0; index < row_count; index++) {
		AjoMetadata metadata = {0};
		char artifact[70];
		char *path = ajo_file_path(root, rows[index].path);
		char *source;
		size_t source_length;
		if (!path || !(source = ajo_read_file(path, &source_length))) {
			free(path);
			ajo_fail("manifest test is missing: %s", rows[index].path);
			goto done;
		}
		if (ajo_metadata(rows[index].path, source, &metadata) ||
			ajo_validate_row(&rows[index], &metadata, exclusions,
				exclusion_count, rows[0].pin) ||
			ajo_compile_row(root, &rows[index], &metadata, artifacts, artifact) ||
			fprintf(stage, AJO_STAGE_SCHEMA "\t%s\t%s\t%s\n",
				rows[index].path, rows[index].mode, artifact) < 0) {
			ajo_metadata_free(&metadata);
			free(source);
			free(path);
			goto done;
		}
		ajo_metadata_free(&metadata);
		free(source);
		free(path);
	}
	if (fclose(stage)) {
		stage = NULL;
		ajo_fail("cannot close stage manifest %s", stage_path);
		goto done;
	}
	stage = NULL;
	if (rename(temporary, output)) {
		ajo_fail("cannot publish staging output %s: %s", output, strerror(errno));
		goto done;
	}
	created = 0;
	printf("[ajo] test262 compiler: staged %zu executions in %s\n", row_count,
		output);
	result = 0;
done:
	if (stage && fclose(stage)) result = -1;
	if (created && ajo_remove_tree(temporary))
		ajo_fail("cannot clean incomplete staging output %s", temporary);
	free(stage_path);
	free(artifacts);
	free(temporary);
	ajo_exclusions_free(exclusions, exclusion_count);
	ajo_rows_free(rows, row_count);
	return result;
}

static int ajo_exception_type(JSContext *ctx, const char *type)
{
	/* Consumes the pending compiler exception. */
	JSValue exception = JS_GetException(ctx), name = JS_UNDEFINED;
	const char *text = NULL;
	int matches = 0;
	if (JS_IsObject(exception)) {
		name = JS_GetPropertyStr(ctx, exception, "name");
		if (!JS_IsException(name)) text = JS_ToCString(ctx, name);
	}
	if (text && !strcmp(text, type)) matches = 1;
	JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, name);
	JS_FreeValue(ctx, exception);
	return matches;
}

static int ajo_check_negative(const char *root, const char *test)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL;
	AjoCompile compile = {0};
	AjoMetadata metadata = {0};
	char *path = NULL, *source = NULL;
	size_t length;
	JSValue value = JS_UNDEFINED;
	int expected = 0, result = -1;
	path = ajo_file_path(root, test);
	source = path ? ajo_read_file(path, &length) : NULL;
	if (!source || ajo_metadata(test, source, &metadata)) goto done;
	if (strcmp(metadata.phase, "parse") && strcmp(metadata.phase, "resolution")) {
		ajo_fail("compiler negative fixture %s is not parse/resolution", test);
		goto done;
	}
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContext(runtime) : NULL;
	if (!ctx) goto done;
	compile.ctx = ctx;
	compile.root = realpath(root, NULL);
	compile.entry = test;
	if (!compile.root) goto done;
	JS_SetModuleLoaderFunc2(runtime, NULL, ajo_module_loader,
		js_module_check_attributes, &compile);
	value = JS_Eval(ctx, source, length, test,
		(metadata.module ? JS_EVAL_TYPE_MODULE : JS_EVAL_TYPE_GLOBAL) |
		JS_EVAL_FLAG_COMPILE_ONLY |
		(metadata.module ? 0 : JS_EVAL_FLAG_STRICT));
	if (!strcmp(metadata.phase, "parse"))
		expected = JS_IsException(value) && !compile.loader_called;
	else if (JS_IsException(value)) expected = compile.loader_failed;
	else expected = JS_ResolveModule(ctx, value) < 0;
	if (!expected || !ajo_exception_type(ctx, metadata.type)) {
		ajo_fail("compiler negative did not fail at %s with %s: %s",
			metadata.phase, metadata.type, test);
		goto done;
	}
	printf("[ajo] test262 compiler negative PASS: %s (%s/%s)\n", test,
		metadata.phase, metadata.type);
	result = 0;
done:
	free(path);
	free(source);
	ajo_metadata_free(&metadata);
	ajo_compile_free(&compile);
	if (ctx) { JS_FreeValue(ctx, value); JS_FreeContext(ctx); }
	if (runtime) JS_FreeRuntime(runtime);
	return result;
}

static int ajo_inspect(const char *root, const char *test, const char *pin)
{
	AjoMetadata metadata = {0};
	char *path = ajo_file_path(root, test), *source = NULL;
	char *features = NULL, *includes = NULL;
	size_t length;
	int result = -1;
	if (!path || !(source = ajo_read_file(path, &length)) ||
		ajo_metadata(test, source, &metadata)) goto done;
	if (metadata.no_strict || metadata.raw ||
		(strcmp(metadata.phase, "positive") && strcmp(metadata.phase, "runtime"))) {
		ajo_fail("%s is outside the parserless execution lane", test);
		goto done;
	}
	features = ajo_strings_join(&metadata.features);
	includes = ajo_strings_join(&metadata.includes);
	if (!features || !includes) goto done;
	printf(AJO_MANIFEST_SCHEMA "\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n",
		test, metadata.module ? "module" : "strict", metadata.phase,
		metadata.type, features, includes, pin);
	result = 0;
done:
	free(includes);
	free(features);
	free(source);
	free(path);
	ajo_metadata_free(&metadata);
	return result;
}

int main(int argc, char **argv)
{
	if (argc == 6 && !strcmp(argv[1], "--compile"))
		return ajo_compile_manifest(argv[2], argv[3], argv[4], argv[5]) != 0;
	if (argc == 4 && !strcmp(argv[1], "--check-negative"))
		return ajo_check_negative(argv[2], argv[3]) != 0;
	if (argc == 5 && !strcmp(argv[1], "--inspect"))
		return ajo_inspect(argv[2], argv[3], argv[4]) != 0;
	fprintf(stderr, "usage: ajo-test262-compile --compile <test262-root> "
		"<manifest> <exclusions> <new-stage-dir>\n"
		"       ajo-test262-compile --check-negative <test262-root> <test>\n"
		"       ajo-test262-compile --inspect <test262-root> <test> <source-pin>\n");
	return 2;
}
