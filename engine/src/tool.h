#ifndef AJO_TOOL_H
#define AJO_TOOL_H
/* Build-host helpers shared by ajo-engine-compiler and the test262 compiler. */
#include <dirent.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "quickjs.h"
#include "validate.h"

typedef struct { char **items; size_t count; } Strings;

__attribute__((format(printf, 1, 2)))
static inline int fail(const char *format, ...)
{
	va_list arguments;
	fputs("[ajo] [error] ", stderr);
	va_start(arguments, format);
	vfprintf(stderr, format, arguments);
	va_end(arguments);
	fputc('\n', stderr);
	return -1;
}

/* Consumes and reports the context's pending exception. */
static inline void dump_exception(JSContext *ctx, const char *path)
{
	JSValue exception = JS_GetException(ctx);
	const char *text = JS_ToCString(ctx, exception);
	fail("%s: %s", path, text ? text : "JavaScript exception");
	JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, exception);
}

static inline int strings_has(const Strings *strings, const char *text)
{
	size_t index;
	for (index = 0; index < strings->count; index++)
		if (!strcmp(strings->items[index], text)) return 1;
	return 0;
}

static inline void strings_free(Strings *strings)
{
	size_t index;
	for (index = 0; index < strings->count; index++) free(strings->items[index]);
	free(strings->items);
	memset(strings, 0, sizeof(*strings));
}

/* Resolves name strictly beneath root to an owned canonical path of a regular
   file or directory. The root itself is refused, so a client directory can
   never publish the server modules beside it; no_link refuses a final link. */
static inline char *resolve_path(const char *root, const char *name, int directory, int no_link)
{
	struct stat info; size_t root_length = strlen(root), length; char *joined, *resolved;
	if (!ajo_validate_relative_path(name)) return NULL;
	length = root_length + strlen(name) + 2; joined = malloc(length); if (!joined) return NULL;
	snprintf(joined, length, "%s/%s", root, name);
	if ((no_link ? lstat(joined, &info) : stat(joined, &info)) < 0 || (no_link && S_ISLNK(info.st_mode))) {
		free(joined); return NULL;
	}
	resolved = realpath(joined, NULL); free(joined); if (!resolved) return NULL;
	if (!ajo_fs_within(root, root_length, resolved) || !strcmp(resolved, root) ||
		stat(resolved, &info) < 0 || (directory ? !S_ISDIR(info.st_mode) : !S_ISREG(info.st_mode))) {
		free(resolved); return NULL;
	}
	return resolved;
}

/* Removes a tree without following links; stops at the first failure. */
static inline int remove_tree(const char *path)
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
			remove_tree(child) : unlink(child))) failed = 1;
		free(child);
		if (failed) break;
	}
	if (closedir(directory)) failed = 1;
	if (!failed && rmdir(path)) failed = 1;
	return failed ? -1 : 0;
}
#endif
