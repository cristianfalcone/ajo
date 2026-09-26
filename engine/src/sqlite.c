#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <sqlite3.h>
#include "quickjs.h"
#include "modules.h"
typedef struct AjoSqliteDatabase AjoSqliteDatabase; typedef struct AjoSqliteStatement AjoSqliteStatement; typedef struct AjoSqliteIterator AjoSqliteIterator;
typedef struct { char *path; const char *base; int directory; } AjoSqlitePath; /* Owns path and directory; base borrows path. */
struct AjoSqliteDatabase { sqlite3 *handle; AjoSqliteStatement *statements; }; /* Owns handle and statement links. */
struct AjoSqliteStatement {
	sqlite3_stmt *handle; AjoSqliteDatabase *database; AjoSqliteStatement *next;
	AjoSqliteIterator *iterator; JSValue database_value;
};
struct AjoSqliteIterator { AjoSqliteStatement *statement; JSValue statement_value; int done; }; /* done marks a legitimate release; a cleared statement without it was finalized mid-iteration. */
static JSClassID ajo_sqlite_database_class, ajo_sqlite_statement_class, ajo_sqlite_iterator_class;
static int ajo_sqlite_set(JSContext *ctx, JSValueConst object, const char *name, JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E); /* Consumes value. */
}
static JSValue ajo_sqlite_error(JSContext *ctx, sqlite3 *database, int code) {
	JSValue error = JS_NewError(ctx);
	const char *message = database ? sqlite3_errmsg(database) : sqlite3_errstr(code);
	if (JS_IsException(error)) { return error; }
	if (ajo_sqlite_set(ctx, error, "message", JS_NewString(ctx, message)) < 0 ||
		ajo_sqlite_set(ctx, error, "code", JS_NewInt32(ctx, code)) < 0 ||
		ajo_sqlite_set(ctx, error, "extendedCode", JS_NewInt32(ctx,
			database ? sqlite3_extended_errcode(database) : code)) < 0) {
		JS_FreeValue(ctx, error); return JS_EXCEPTION;
	}
	return JS_Throw(ctx, error);
}
static void ajo_sqlite_path_free(AjoSqlitePath *path) {
	if (path->directory >= 0) { close(path->directory); }
	free(path->path); memset(path, 0, sizeof(*path)); path->directory = -1;
}
static int ajo_sqlite_path_validate(JSContext *ctx, JSValueConst value,
	const char *label, int allow_memory, AjoSqlitePath *path) {
	memset(path, 0, sizeof(*path)); path->directory = -1;
	if (ajo_fs_path_value(ctx, value, label, &path->path) < 0) { return -1; }
	if (!strcmp(path->path, ":memory:")) {
		if (!allow_memory) {
			JS_ThrowTypeError(ctx, "backup destination must be an absolute file path"); return -1;
		}
		return 0;
	}
	/* Prove the real parent through fs authority; SQLite needs a plain path for its VFS sidecars. */
	path->directory = ajo_fs_open_parent_authorized(ctx, path->path, &path->base);
	if (path->directory < 0) { return -1; }
	return 0;
}
static int ajo_sqlite_authorize(void *opaque, int action, const char *first,
	const char *second, const char *database, const char *trigger) {
	(void)opaque; (void)database; (void)trigger;
	/* An empty filename is SQLite's own transient database (plain VACUUM,
	   ATTACH ''), kept in memory by temp_store; caller paths stay denied. */
	if (action == SQLITE_ATTACH && (!first || *first)) { return SQLITE_DENY; }
	if (action == SQLITE_PRAGMA && first && ((second && !strcasecmp(first, "temp_store")) ||
		!strcasecmp(first, "temp_store_directory") ||
		!strcasecmp(first, "data_store_directory"))) { return SQLITE_DENY; }
	if (action == SQLITE_FUNCTION && second && !strcasecmp(second, "load_extension")) {
		return SQLITE_DENY;
	}
	return SQLITE_OK;
}
static JSValue ajo_sqlite_integer(JSContext *ctx, sqlite3_int64 value) {
	return value >= -9007199254740991LL && value <= 9007199254740991LL ?
		JS_NewInt64(ctx, value) : JS_NewBigInt64(ctx, value);
}
static JSValue ajo_sqlite_row(JSContext *ctx, AjoSqliteStatement *statement) {
	JSValue row = JS_NewObject(ctx), value; int column, count = sqlite3_column_count(statement->handle);
	if (JS_IsException(row)) { return row; }
	for (column = 0; column < count; column++) {
		const char *name = sqlite3_column_name(statement->handle, column);
		if (!name) { JS_FreeValue(ctx, row); return ajo_sqlite_error(ctx, statement->database->handle, sqlite3_errcode(statement->database->handle)); }
		switch (sqlite3_column_type(statement->handle, column)) {
		case SQLITE_NULL: value = JS_NULL; break;
		case SQLITE_INTEGER: value = ajo_sqlite_integer(ctx, sqlite3_column_int64(statement->handle, column)); break;
		case SQLITE_FLOAT: value = JS_NewFloat64(ctx, sqlite3_column_double(statement->handle, column)); break;
		case SQLITE_TEXT: {
			const unsigned char *text = sqlite3_column_text(statement->handle, column);
			int length = sqlite3_column_bytes(statement->handle, column);
			if (!text && sqlite3_errcode(statement->database->handle) != SQLITE_OK) { JS_FreeValue(ctx, row); return ajo_sqlite_error(ctx, statement->database->handle, sqlite3_errcode(statement->database->handle)); }
			value = JS_NewStringLen(ctx, (const char *)text, (size_t)length); break;
		}
		default: {
			const void *bytes = sqlite3_column_blob(statement->handle, column); int length = sqlite3_column_bytes(statement->handle, column);
			if (!bytes && sqlite3_errcode(statement->database->handle) != SQLITE_OK) { JS_FreeValue(ctx, row); return ajo_sqlite_error(ctx, statement->database->handle, sqlite3_errcode(statement->database->handle)); }
			value = JS_NewUint8ArrayCopy(ctx, bytes, (size_t)length); break;
		}
		}
		if (JS_IsException(value) || ajo_sqlite_set(ctx, row, name, value) < 0) {
			JS_FreeValue(ctx, row); return JS_EXCEPTION;
		}
	}
	return row;
}
static int ajo_statement_native_finalize(AjoSqliteStatement *statement) {
	AjoSqliteStatement **link; int code;
	if (!statement->handle) { return SQLITE_OK; }
	if (statement->iterator) { statement->iterator->statement = NULL; statement->iterator = NULL; }
	for (link = &statement->database->statements; *link != statement; link = &(*link)->next) {}
	*link = statement->next; code = sqlite3_finalize(statement->handle);
	statement->handle = NULL; statement->database = NULL; statement->next = NULL; return code;
}
static void ajo_statement_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoSqliteStatement *statement = JS_GetOpaque(value, ajo_sqlite_statement_class);
	if (!statement) { return; }
	ajo_statement_native_finalize(statement); JS_FreeValueRT(runtime, statement->database_value); free(statement);
}
static void ajo_statement_mark(JSRuntime *runtime, JSValueConst value, JS_MarkFunc *mark) {
	AjoSqliteStatement *statement = JS_GetOpaque(value, ajo_sqlite_statement_class);
	if (statement) { JS_MarkValue(runtime, statement->database_value, mark); }
}
static void ajo_database_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoSqliteDatabase *database = JS_GetOpaque(value, ajo_sqlite_database_class);
	if (!database) { return; }
	while (database->statements) {
		AjoSqliteStatement *statement = database->statements; ajo_statement_native_finalize(statement);
		JS_FreeValueRT(runtime, statement->database_value); statement->database_value = JS_UNDEFINED;
	}
	if (database->handle) { sqlite3_close_v2(database->handle); }
	free(database);
}
static void ajo_iterator_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoSqliteIterator *iterator = JS_GetOpaque(value, ajo_sqlite_iterator_class);
	if (!iterator) { return; }
	if (iterator->statement) {
		sqlite3_reset(iterator->statement->handle); sqlite3_clear_bindings(iterator->statement->handle);
		iterator->statement->iterator = NULL;
	}
	JS_FreeValueRT(runtime, iterator->statement_value); free(iterator);
}
static void ajo_iterator_mark(JSRuntime *runtime, JSValueConst value, JS_MarkFunc *mark) {
	AjoSqliteIterator *iterator = JS_GetOpaque(value, ajo_sqlite_iterator_class);
	if (iterator) { JS_MarkValue(runtime, iterator->statement_value, mark); }
}
static int ajo_statement_reset(JSContext *ctx, AjoSqliteStatement *statement) {
	int code;
	if (statement->iterator) { JS_ThrowPlainError(ctx, "statement has an active iterator"); return -1; }
	code = sqlite3_reset(statement->handle);
	if (code != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, code); sqlite3_clear_bindings(statement->handle); return -1; }
	code = sqlite3_clear_bindings(statement->handle);
	if (code != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, code); return -1; }
	return 0;
}
static int ajo_sqlite_bind_value(JSContext *ctx, AjoSqliteStatement *statement, int index, JSValueConst value) {
	int code = SQLITE_OK; double number;
	if (JS_IsUndefined(value)) { JS_ThrowTypeError(ctx, "undefined is not a SQLite value"); return -1; }
	if (JS_IsNull(value)) { code = sqlite3_bind_null(statement->handle, index); }
	else if (JS_IsBool(value)) { code = sqlite3_bind_int(statement->handle, index, JS_ToBool(ctx, value)); }
	else if (JS_IsBigInt(value)) {
		JSValue roundtrip; int equal; int64_t wide;
		if (JS_ToBigInt64(ctx, &wide, value) < 0) { return -1; }
		roundtrip = JS_NewBigInt64(ctx, wide); if (JS_IsException(roundtrip)) { return -1; }
		equal = JS_IsStrictEqual(ctx, value, roundtrip); JS_FreeValue(ctx, roundtrip);
		if (!equal) { JS_ThrowRangeError(ctx, "BigInt exceeds SQLite int64 range"); return -1; }
		code = sqlite3_bind_int64(statement->handle, index, wide);
	} else if (JS_IsNumber(value)) {
		if (JS_ToFloat64(ctx, &number, value) < 0) { return -1; }
		/* Integral doubles beyond int64 stay REAL: the double IS the value. */
		if (isfinite(number) && floor(number) == number &&
			number >= -9223372036854775808.0 && number < 9223372036854775808.0) {
			code = sqlite3_bind_int64(statement->handle, index, (sqlite3_int64)number);
		} else { code = sqlite3_bind_double(statement->handle, index, number); }
	} else if (JS_IsString(value)) {
		const char *text; size_t length; text = JS_ToCStringLen(ctx, &length, value); if (!text) { return -1; }
		code = sqlite3_bind_text64(statement->handle, index, text, (sqlite3_uint64)length, SQLITE_TRANSIENT, SQLITE_UTF8); JS_FreeCString(ctx, text);
	} else if (JS_GetTypedArrayType(value) == JS_TYPED_ARRAY_UINT8) {
		const uint8_t *bytes; size_t length; bytes = JS_GetUint8Array(ctx, &length, value);
		if (!bytes && JS_HasException(ctx)) { return -1; }
		code = sqlite3_bind_blob64(statement->handle, index, bytes, (sqlite3_uint64)length, SQLITE_TRANSIENT);
	} else { JS_ThrowTypeError(ctx, "unsupported SQLite value"); return -1; }
	if (code != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, code); return -1; }
	return 0;
}
static int ajo_plain_object(JSContext *ctx, JSValueConst value) {
	JSValue prototype = JS_UNDEFINED, global = JS_UNDEFINED, object = JS_UNDEFINED, base = JS_UNDEFINED; int result = 0;
	if (!JS_IsObject(value) || JS_IsArray(value) || JS_IsFunction(ctx, value) || JS_IsProxy(value)) { return 0; }
	prototype = JS_GetPrototype(ctx, value); if (JS_IsException(prototype)) { return -1; }
	if (JS_IsNull(prototype)) { result = 1; goto done; }
	global = JS_GetGlobalObject(ctx); object = JS_GetPropertyStr(ctx, global, "Object"); base = JS_GetPropertyStr(ctx, object, "prototype");
	if (JS_IsException(global) || JS_IsException(object) || JS_IsException(base)) { result = -1; }
	else { result = JS_IsStrictEqual(ctx, prototype, base); }
done:
	JS_FreeValue(ctx, base); JS_FreeValue(ctx, object); JS_FreeValue(ctx, global); JS_FreeValue(ctx, prototype); return result;
}
static int ajo_parameter_matches(AjoSqliteStatement *statement, const char *name) {
	int index, count = sqlite3_bind_parameter_count(statement->handle);
	for (index = 1; index <= count; index++) {
		const char *parameter = sqlite3_bind_parameter_name(statement->handle, index);
		if (parameter && strchr(":@$", parameter[0]) && !strcmp(parameter + 1, name)) { return 1; }
	}
	return 0;
}
static int ajo_statement_bind(JSContext *ctx, AjoSqliteStatement *statement, int argc, JSValueConst *argv) {
	JSPropertyEnum *properties = NULL; uint32_t length = 0, property; int index, count, plain;
	if (ajo_statement_reset(ctx, statement) < 0) { return -1; }
	count = sqlite3_bind_parameter_count(statement->handle);
	if (!argc || JS_IsUndefined(argv[0])) {
		if (count) { JS_ThrowTypeError(ctx, "missing SQLite parameters"); return -1; }
		return 0;
	}
	if (JS_IsArray(argv[0])) {
		int64_t array_length; if (JS_GetLength(ctx, argv[0], &array_length) < 0) { return -1; }
		if (array_length != count) { JS_ThrowTypeError(ctx, "SQLite parameter count mismatch"); return -1; }
		for (index = 0; index < count; index++) {
			JSValue value = JS_GetPropertyUint32(ctx, argv[0], (uint32_t)index);
			/* The property get can run JS that finalizes this statement. */
			if (!JS_IsException(value) && !statement->handle) { JS_FreeValue(ctx, value); JS_ThrowPlainError(ctx, "statement was finalized during bind"); return -1; }
			if (JS_IsException(value) || ajo_sqlite_bind_value(ctx, statement, index + 1, value) < 0) { JS_FreeValue(ctx, value); return -1; }
			JS_FreeValue(ctx, value);
		}
		return 0;
	}
	plain = ajo_plain_object(ctx, argv[0]); if (plain <= 0) { if (!plain) { JS_ThrowTypeError(ctx, "SQLite parameters must be an array or plain object"); } return -1; }
	if (JS_GetOwnPropertyNames(ctx, &properties, &length, argv[0], JS_GPN_STRING_MASK | JS_GPN_SYMBOL_MASK) < 0) { return -1; }
	for (property = 0; property < length; property++) {
		const char *name = JS_AtomToCString(ctx, properties[property].atom);
		if (!name || !ajo_parameter_matches(statement, name)) { JS_FreeCString(ctx, name); JS_FreePropertyEnum(ctx, properties, length); JS_ThrowTypeError(ctx, "extra SQLite parameter"); return -1; }
		JS_FreeCString(ctx, name);
	}
	for (index = 1; index <= count; index++) {
		const char *parameter = sqlite3_bind_parameter_name(statement->handle, index); JSValue value = JS_UNDEFINED; int found = 0;
		if (!parameter || !strchr(":@$", parameter[0])) { JS_FreePropertyEnum(ctx, properties, length); JS_ThrowTypeError(ctx, "named SQLite parameters required"); return -1; }
		for (property = 0; property < length; property++) {
			const char *name = JS_AtomToCString(ctx, properties[property].atom);
			if (!name) { JS_FreePropertyEnum(ctx, properties, length); return -1; }
			found = !strcmp(parameter + 1, name); JS_FreeCString(ctx, name); if (found) { value = JS_GetProperty(ctx, argv[0], properties[property].atom); break; }
		}
		if (!found) { JS_FreePropertyEnum(ctx, properties, length); JS_ThrowTypeError(ctx, "missing SQLite parameter"); return -1; }
		/* The property get can run JS that finalizes this statement. */
		if (!JS_IsException(value) && !statement->handle) { JS_FreeValue(ctx, value); JS_FreePropertyEnum(ctx, properties, length); JS_ThrowPlainError(ctx, "statement was finalized during bind"); return -1; }
		if (JS_IsException(value) || ajo_sqlite_bind_value(ctx, statement, index, value) < 0) { JS_FreeValue(ctx, value); JS_FreePropertyEnum(ctx, properties, length); return -1; }
		JS_FreeValue(ctx, value);
	}
	JS_FreePropertyEnum(ctx, properties, length); return 0;
}
static int ajo_statement_clean(JSContext *ctx, AjoSqliteStatement *statement) {
	int code = sqlite3_reset(statement->handle), clear = sqlite3_clear_bindings(statement->handle);
	if (code != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, code); return -1; }
	if (clear != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, clear); return -1; }
	return 0;
}
static JSValue ajo_statement_step(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv, int magic) {
	AjoSqliteStatement *statement = JS_GetOpaque2(ctx, this_value, ajo_sqlite_statement_class);
	JSValue result = JS_UNDEFINED; uint32_t index = 0; int code;
	if (!statement) { return JS_EXCEPTION; }
	if (!statement->handle) { return JS_ThrowPlainError(ctx, "statement is finalized"); }
	if (ajo_statement_bind(ctx, statement, argc, argv) < 0) { return JS_EXCEPTION; }
	if (magic == 0) { result = JS_NewArray(ctx); if (JS_IsException(result)) { ajo_statement_clean(ctx, statement); return result; } }
	for (;;) {
		code = sqlite3_step(statement->handle);
		if (code == SQLITE_ROW) {
			if (magic == 2) { continue; }
			JSValue row = ajo_sqlite_row(ctx, statement);
			if (JS_IsException(row)) { sqlite3_reset(statement->handle); sqlite3_clear_bindings(statement->handle); JS_FreeValue(ctx, result); return JS_EXCEPTION; }
			if (magic == 1) {
				if (ajo_statement_clean(ctx, statement) < 0) { JS_FreeValue(ctx, row); return JS_EXCEPTION; }
				return row;
			}
			if (index == UINT32_MAX) { JS_FreeValue(ctx, row); sqlite3_reset(statement->handle); sqlite3_clear_bindings(statement->handle); JS_FreeValue(ctx, result); return JS_ThrowRangeError(ctx, "too many SQLite rows"); }
			/* Define, never Set: an Array.prototype index accessor must not run JS mid-collection. */
			if (JS_DefinePropertyValueUint32(ctx, result, index++, row, JS_PROP_C_W_E) < 0) { sqlite3_reset(statement->handle); sqlite3_clear_bindings(statement->handle); JS_FreeValue(ctx, result); return JS_EXCEPTION; }
			continue;
		}
		if (code != SQLITE_DONE) {
			JSValue error = ajo_sqlite_error(ctx, statement->database->handle, code);
			sqlite3_reset(statement->handle); sqlite3_clear_bindings(statement->handle); JS_FreeValue(ctx, result); return error;
		}
		break;
	}
	if (ajo_statement_clean(ctx, statement) < 0) { JS_FreeValue(ctx, result); return JS_EXCEPTION; }
	if (magic == 2) {
		result = JS_NewObject(ctx);
		if (JS_IsException(result) || ajo_sqlite_set(ctx, result, "changes", ajo_sqlite_integer(ctx, sqlite3_changes64(statement->database->handle))) < 0 ||
			ajo_sqlite_set(ctx, result, "lastInsertRowid", ajo_sqlite_integer(ctx, sqlite3_last_insert_rowid(statement->database->handle))) < 0) {
			JS_FreeValue(ctx, result); return JS_EXCEPTION;
		}
	}
	return result;
}
static JSValue ajo_iterator_result(JSContext *ctx, JSValue value, int done) {
	JSValue result = JS_NewObject(ctx);
	if (JS_IsException(result)) { JS_FreeValue(ctx, value); return result; }
	if (ajo_sqlite_set(ctx, result, "value", value) < 0 || ajo_sqlite_set(ctx, result, "done", JS_NewBool(ctx, done)) < 0) {
		JS_FreeValue(ctx, result); return JS_EXCEPTION;
	}
	return result;
}
/* Borrows iterator; detaches its statement and consumes its owned
   statement_value on every release path. */
static int ajo_iterator_release(JSContext *ctx, AjoSqliteIterator *iterator) {
	AjoSqliteStatement *statement = iterator->statement; JSValue owner; int code, clear;
	if (!statement) {
		iterator->done = 1; owner = iterator->statement_value;
		iterator->statement_value = JS_UNDEFINED; JS_FreeValue(ctx, owner); return 0;
	}
	code = sqlite3_reset(statement->handle); clear = sqlite3_clear_bindings(statement->handle);
	statement->iterator = NULL; iterator->statement = NULL; iterator->done = 1; owner = iterator->statement_value; iterator->statement_value = JS_UNDEFINED;
	if (code != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, code); JS_FreeValue(ctx, owner); return -1; }
	if (clear != SQLITE_OK) { ajo_sqlite_error(ctx, statement->database->handle, clear); JS_FreeValue(ctx, owner); return -1; }
	JS_FreeValue(ctx, owner); return 0;
}
static JSValue ajo_iterator_next(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteIterator *iterator = JS_GetOpaque2(ctx, this_value, ajo_sqlite_iterator_class); int code; JSValue row;
	(void)argc; (void)argv; if (!iterator) { return JS_EXCEPTION; }
	if (!iterator->statement) {
		/* Without a legitimate release, silence would report truncation as completion. */
		if (!iterator->done) { return JS_ThrowPlainError(ctx, "statement was finalized during iteration"); }
		return ajo_iterator_result(ctx, JS_UNDEFINED, 1);
	}
	code = sqlite3_step(iterator->statement->handle);
	if (code == SQLITE_ROW) { row = ajo_sqlite_row(ctx, iterator->statement); if (JS_IsException(row)) { ajo_iterator_release(ctx, iterator); return row; } return ajo_iterator_result(ctx, row, 0); }
	if (code != SQLITE_DONE) {
		row = ajo_sqlite_error(ctx, iterator->statement->database->handle, code); sqlite3_reset(iterator->statement->handle);
		sqlite3_clear_bindings(iterator->statement->handle); iterator->statement->iterator = NULL; iterator->statement = NULL; iterator->done = 1;
		JS_FreeValue(ctx, iterator->statement_value); iterator->statement_value = JS_UNDEFINED; return row;
	}
	if (ajo_iterator_release(ctx, iterator) < 0) { return JS_EXCEPTION; }
	return ajo_iterator_result(ctx, JS_UNDEFINED, 1);
}
static JSValue ajo_iterator_return(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteIterator *iterator = JS_GetOpaque2(ctx, this_value, ajo_sqlite_iterator_class); (void)argc; (void)argv;
	if (!iterator) { return JS_EXCEPTION; }
	if (ajo_iterator_release(ctx, iterator) < 0) { return JS_EXCEPTION; }
	return ajo_iterator_result(ctx, JS_UNDEFINED, 1);
}
static JSValue ajo_iterator_self(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	(void)argc; (void)argv; return JS_DupValue(ctx, this_value);
}
static JSValue ajo_statement_iterate(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteStatement *statement = JS_GetOpaque2(ctx, this_value, ajo_sqlite_statement_class); AjoSqliteIterator *iterator; JSValue object;
	if (!statement) { return JS_EXCEPTION; }
	if (!statement->handle) { return JS_ThrowPlainError(ctx, "statement is finalized"); }
	if (ajo_statement_bind(ctx, statement, argc, argv) < 0) { return JS_EXCEPTION; }
	iterator = calloc(1, sizeof(*iterator)); if (!iterator) { ajo_statement_clean(ctx, statement); return JS_ThrowOutOfMemory(ctx); } iterator->statement_value = JS_UNDEFINED;
	object = JS_NewObjectClass(ctx, ajo_sqlite_iterator_class);
	if (JS_IsException(object) || JS_SetOpaque(object, iterator) < 0) { JS_FreeValue(ctx, object); free(iterator); ajo_statement_clean(ctx, statement); return JS_EXCEPTION; }
	iterator->statement = statement; iterator->statement_value = JS_DupValue(ctx, this_value); statement->iterator = iterator; return object;
}
static JSValue ajo_statement_finalize(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteStatement *statement = JS_GetOpaque2(ctx, this_value, ajo_sqlite_statement_class); AjoSqliteDatabase *database; JSValue result; int code;
	(void)argc; (void)argv; if (!statement) { return JS_EXCEPTION; }
	if (!statement->handle) { return JS_UNDEFINED; }
	database = statement->database; code = ajo_statement_native_finalize(statement);
	/* Releasing database_value can run the database finalizer, so the error is read first. */
	result = code == SQLITE_OK ? JS_UNDEFINED : ajo_sqlite_error(ctx, database->handle, code);
	JS_FreeValue(ctx, statement->database_value); statement->database_value = JS_UNDEFINED; return result;
}
static JSValue ajo_database_close(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteDatabase *database = JS_GetOpaque2(ctx, this_value, ajo_sqlite_database_class); int code, failed = 0;
	(void)argc; (void)argv; if (!database) { return JS_EXCEPTION; }
	if (!database->handle) { return JS_UNDEFINED; }
	while (database->statements) {
		AjoSqliteStatement *statement = database->statements; code = ajo_statement_native_finalize(statement);
		JS_FreeValue(ctx, statement->database_value); statement->database_value = JS_UNDEFINED;
		if (code != SQLITE_OK && !failed) { ajo_sqlite_error(ctx, database->handle, code); failed = 1; }
	}
	code = sqlite3_close(database->handle); if (code == SQLITE_OK) { database->handle = NULL; }
	if (failed) { return JS_EXCEPTION; }
	return code == SQLITE_OK ? JS_UNDEFINED : ajo_sqlite_error(ctx, database->handle, code);
}
static JSValue ajo_database_exec(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteDatabase *database = JS_GetOpaque2(ctx, this_value, ajo_sqlite_database_class); const char *sql; size_t length; int code; if (!database) { return JS_EXCEPTION; } if (!database->handle) { return JS_ThrowPlainError(ctx, "database is closed"); } if (argc != 1 || !JS_IsString(argv[0])) { return JS_ThrowTypeError(ctx, "exec requires a SQL string"); } sql = JS_ToCStringLen(ctx, &length, argv[0]); if (!sql) { return JS_EXCEPTION; } if (memchr(sql, '\0', length)) { JS_FreeCString(ctx, sql); return JS_ThrowTypeError(ctx, "SQL must not contain NUL"); } code = sqlite3_exec(database->handle, sql, NULL, NULL, NULL); JS_FreeCString(ctx, sql); return code == SQLITE_OK ? JS_UNDEFINED : ajo_sqlite_error(ctx, database->handle, code);
}
static JSValue ajo_database_prepare(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteDatabase *database = JS_GetOpaque2(ctx, this_value, ajo_sqlite_database_class); AjoSqliteStatement *statement; sqlite3_stmt *handle = NULL, *extra; JSValue object, error; const char *sql, *tail, *next; size_t length; int code; if (!database) { return JS_EXCEPTION; } if (!database->handle) { return JS_ThrowPlainError(ctx, "database is closed"); } if (argc != 1 || !JS_IsString(argv[0])) { return JS_ThrowTypeError(ctx, "prepare requires a SQL string"); } sql = JS_ToCStringLen(ctx, &length, argv[0]); if (!sql) { return JS_EXCEPTION; } if (memchr(sql, '\0', length)) { JS_FreeCString(ctx, sql); return JS_ThrowTypeError(ctx, "SQL must not contain NUL"); }
	code = sqlite3_prepare_v2(database->handle, sql, -1, &handle, &tail); if (code != SQLITE_OK) { error = ajo_sqlite_error(ctx, database->handle, code); JS_FreeCString(ctx, sql); return error; }
	while (*tail) { extra = NULL; code = sqlite3_prepare_v2(database->handle, tail, -1, &extra, &next); if (code != SQLITE_OK) { error = ajo_sqlite_error(ctx, database->handle, code); sqlite3_finalize(handle); JS_FreeCString(ctx, sql); return error; } if (extra) { sqlite3_finalize(extra); sqlite3_finalize(handle); JS_FreeCString(ctx, sql); return JS_ThrowTypeError(ctx, "prepare requires one statement"); } if (next == tail) { break; } tail = next; }
	JS_FreeCString(ctx, sql); if (!handle) { return JS_ThrowTypeError(ctx, "prepare requires one statement"); } statement = calloc(1, sizeof(*statement)); if (!statement) { sqlite3_finalize(handle); return JS_ThrowOutOfMemory(ctx); } statement->database_value = JS_UNDEFINED; object = JS_NewObjectClass(ctx, ajo_sqlite_statement_class); if (JS_IsException(object) || ajo_sqlite_set(ctx, object, "reader", JS_NewBool(ctx, sqlite3_column_count(handle) > 0)) < 0 || JS_SetOpaque(object, statement) < 0) { JS_FreeValue(ctx, object); sqlite3_finalize(handle); free(statement); return JS_EXCEPTION; }
	statement->handle = handle; statement->database = database; statement->database_value = JS_DupValue(ctx, this_value); statement->next = database->statements; database->statements = statement; return object; /* Statement owns database_value; database owns the native-list link. */
}
static int ajo_sqlite_option(JSContext *ctx, JSValueConst options, const char *name, int fallback, int *result) {
	JSValue value = JS_GetPropertyStr(ctx, options, name); if (JS_IsException(value)) { return -1; } if (JS_IsUndefined(value)) { *result = fallback; } else if (!JS_IsBool(value)) { JS_FreeValue(ctx, value); JS_ThrowTypeError(ctx, "SQLite options must be booleans"); return -1; } else { *result = JS_ToBool(ctx, value); } JS_FreeValue(ctx, value); return 0;
}
static int ajo_sqlite_wal(void *opaque, int count, char **values, char **names) {
	(void)names; if (count != 1 || !values[0] || strcmp(values[0], "wal")) { return 1; } *(int *)opaque = 1; return 0;
}
static int ajo_sqlite_delete(void *opaque, int count, char **values, char **names) {
	(void)names; if (count != 1 || !values[0] || strcmp(values[0], "delete")) { return 1; } *(int *)opaque = 1; return 0;
}
static int ajo_sqlite_memory(void *opaque, int count, char **values, char **names) {
	(void)names; if (count != 1 || !values[0] || strcmp(values[0], "2")) { return 1; } *(int *)opaque = 1; return 0;
}
/* Temporary tables, transient indices and VACUUM scratch space must live in
   memory: the ambient temp directory sits outside the declared roots. The
   pragma runs first; the authorizer installed here then makes it final. */
static int ajo_sqlite_confine_temp(sqlite3 *handle) {
	int memory = 0;
	int code = sqlite3_exec(handle, "PRAGMA temp_store=MEMORY; PRAGMA temp_store",
		ajo_sqlite_memory, &memory, NULL);
	if (code == SQLITE_OK && !memory) { code = SQLITE_ERROR; }
	if (code == SQLITE_OK) { code = sqlite3_set_authorizer(handle, ajo_sqlite_authorize, NULL); }
	return code;
}
static JSValue ajo_sqlite_remove_partial(JSContext *ctx, AjoSqlitePath *path,
	JSValue error) {
	JSValue cause; int saved;
	if (unlinkat(path->directory, path->base, 0) == 0 || errno == ENOENT) { return error; }
	saved = errno;
	if (JS_HasException(ctx)) { cause = JS_GetException(ctx); JS_FreeValue(ctx, cause); }
	return JS_ThrowInternalError(ctx, "cannot remove partial backup destination %s: %s",
		path->path, strerror(saved));
}
static JSValue ajo_sqlite_backup(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteDatabase *source; sqlite3 *destination = NULL; sqlite3_backup *backup = NULL;
	AjoSqlitePath path = {NULL, NULL, -1}; JSValue error;
	int code, finish, saved, waits = 0, deleted = 0, fd; (void)this_value;
	if (argc != 2 || !(source = JS_GetOpaque2(ctx, argv[0], ajo_sqlite_database_class)) || !JS_IsString(argv[1])) {
		if (!JS_HasException(ctx)) { JS_ThrowTypeError(ctx, "backup requires an open database and destination path"); }
		return JS_EXCEPTION;
	}
	if (!source->handle) { return JS_ThrowPlainError(ctx, "database is closed"); }
	if (ajo_sqlite_path_validate(ctx, argv[1], "backup destination", 0, &path) < 0) {
		ajo_sqlite_path_free(&path); return JS_EXCEPTION;
	}
	/* SQLITE_OPEN_EXCLUSIVE is VFS-only; reserve the name atomically and privately. */
	fd = openat(path.directory, path.base,
		O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
	if (fd < 0) {
		saved = errno;
		error = saved == EEXIST ? JS_ThrowInternalError(ctx, "backup destination already exists: %s", path.path) :
			JS_ThrowInternalError(ctx, "cannot create backup destination %s: %s", path.path, strerror(saved));
		ajo_sqlite_path_free(&path); return error;
	}
	if (close(fd) < 0) {
		saved = errno;
		error = JS_ThrowInternalError(ctx, "cannot close new backup destination %s: %s", path.path, strerror(saved));
		error = ajo_sqlite_remove_partial(ctx, &path, error);
		ajo_sqlite_path_free(&path); return error;
	}
	code = sqlite3_open_v2(path.path, &destination,
		SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, NULL);
	if (code != SQLITE_OK) {
		goto failed;
	}
	code = ajo_sqlite_confine_temp(destination);
	if (code != SQLITE_OK) { goto failed; }
	backup = sqlite3_backup_init(destination, "main", source->handle, "main");
	if (!backup) { code = sqlite3_errcode(destination); goto failed; }
	/* SQLite is synchronous in this module; bounded page steps preserve that contract. */
	for (;;) {
		code = sqlite3_backup_step(backup, 128);
		if (code == SQLITE_OK) { continue; }
		if (code == SQLITE_BUSY && waits++ < 5000) { sqlite3_sleep(1); continue; }
		/* SQLITE_LOCKED is the same source handle writing; this synchronous call cannot release it. */
		break;
	}
	finish = sqlite3_backup_finish(backup); backup = NULL;
	if (code == SQLITE_DONE) { code = finish; }
	if (code != SQLITE_OK) { goto failed; }
	code = sqlite3_exec(destination, "PRAGMA journal_mode=DELETE", ajo_sqlite_delete, &deleted, NULL);
	if (code == SQLITE_OK && !deleted) { code = SQLITE_ERROR; }
	if (code != SQLITE_OK) { goto failed; }
	code = sqlite3_close(destination);
	if (code != SQLITE_OK) {
		goto failed;
	}
	destination = NULL;
	/* A backup the caller was told succeeded must survive power loss: sync
	   the completed file and the directory entry that names it. */
	{
		int synced = openat(path.directory, path.base, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
		saved = 0;
		if (synced < 0) { saved = errno; }
		else { if (fsync(synced) < 0) { saved = errno; } close(synced); }
		if (!saved && fsync(path.directory) < 0) { saved = errno; }
		if (saved) {
			error = JS_ThrowInternalError(ctx, "cannot sync backup destination %s: %s", path.path, strerror(saved));
			error = ajo_sqlite_remove_partial(ctx, &path, error);
			ajo_sqlite_path_free(&path); return error;
		}
	}
	ajo_sqlite_path_free(&path); return JS_UNDEFINED;
failed:
	if (backup) { finish = sqlite3_backup_finish(backup); if (code == SQLITE_OK) { code = finish; } }
	error = ajo_sqlite_error(ctx, destination, code);
	if (destination && sqlite3_close(destination) != SQLITE_OK) { sqlite3_close_v2(destination); }
	error = ajo_sqlite_remove_partial(ctx, &path, error);
	ajo_sqlite_path_free(&path); return error;
}
static JSValue ajo_sqlite_open(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoSqliteDatabase *database; sqlite3 *handle = NULL; JSValue object, error;
	AjoSqlitePath path = {NULL, NULL, -1}; int readonly = 0, create = 1;
	int wal = 0, flags, code; (void)this_value;
	if (argc < 1 || argc > 2 || !JS_IsString(argv[0])) { return JS_ThrowTypeError(ctx, "open requires a path and optional options"); }
	if (argc == 2 && !JS_IsUndefined(argv[1])) {
		if (!JS_IsObject(argv[1]) || ajo_sqlite_option(ctx, argv[1], "readonly", 0, &readonly) < 0 ||
			ajo_sqlite_option(ctx, argv[1], "create", 1, &create) < 0) {
			if (!JS_HasException(ctx)) { JS_ThrowTypeError(ctx, "SQLite options must be an object"); }
			return JS_EXCEPTION;
		}
	}
	if (ajo_sqlite_path_validate(ctx, argv[0], "SQLite path", 1, &path) < 0) {
		ajo_sqlite_path_free(&path); return JS_EXCEPTION;
	}
	flags = (readonly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE |
		(create ? SQLITE_OPEN_CREATE : 0)) | SQLITE_OPEN_NOFOLLOW;
	code = sqlite3_open_v2(path.path, &handle, flags, NULL);
	if (code == SQLITE_OK) { code = ajo_sqlite_confine_temp(handle); }
	if (code != SQLITE_OK) {
		error = ajo_sqlite_error(ctx, handle, code); if (handle) { sqlite3_close(handle); }
		ajo_sqlite_path_free(&path); return error;
	}
	code = sqlite3_busy_timeout(handle, 5000);
	if (code == SQLITE_OK) { code = sqlite3_exec(handle, "PRAGMA foreign_keys=ON", NULL, NULL, NULL); }
	if (code == SQLITE_OK && !readonly && path.directory >= 0) {
		code = sqlite3_exec(handle, "PRAGMA journal_mode=WAL", ajo_sqlite_wal, &wal, NULL);
		if (code == SQLITE_OK && !wal) { code = SQLITE_ERROR; }
	}
	/* FULL, not NORMAL: in WAL a committed transaction must survive power loss,
	 * or the backup contract cannot call any write durable. */
	if (code == SQLITE_OK) { code = sqlite3_exec(handle, "PRAGMA synchronous=FULL", NULL, NULL, NULL); }
	if (code != SQLITE_OK) {
		error = ajo_sqlite_error(ctx, handle, code); sqlite3_close(handle);
		ajo_sqlite_path_free(&path); return error;
	}
	database = calloc(1, sizeof(*database));
	if (!database) { sqlite3_close(handle); ajo_sqlite_path_free(&path); return JS_ThrowOutOfMemory(ctx); }
	database->handle = handle;
	object = JS_NewObjectClass(ctx, ajo_sqlite_database_class);
	if (JS_IsException(object) || JS_SetOpaque(object, database) < 0) {
		JS_FreeValue(ctx, object); sqlite3_close(handle); free(database);
		ajo_sqlite_path_free(&path); return JS_EXCEPTION;
	}
	ajo_sqlite_path_free(&path); return object;
}
static const JSCFunctionListEntry ajo_database_functions[] = { JS_CFUNC_DEF("prepare", 1, ajo_database_prepare), JS_CFUNC_DEF("exec", 1, ajo_database_exec), JS_CFUNC_DEF("close", 0, ajo_database_close) };
static const JSCFunctionListEntry ajo_statement_functions[] = { JS_CFUNC_MAGIC_DEF("all", 1, ajo_statement_step, 0), JS_CFUNC_MAGIC_DEF("get", 1, ajo_statement_step, 1), JS_CFUNC_MAGIC_DEF("run", 1, ajo_statement_step, 2), JS_CFUNC_DEF("iterate", 1, ajo_statement_iterate), JS_CFUNC_DEF("finalize", 0, ajo_statement_finalize) };
static const JSCFunctionListEntry ajo_iterator_functions[] = { JS_CFUNC_DEF("next", 0, ajo_iterator_next), JS_CFUNC_DEF("return", 0, ajo_iterator_return), JS_CFUNC_DEF("[Symbol.iterator]", 0, ajo_iterator_self) };
static const JSClassDef ajo_database_definition = { "AjoSqliteDatabase", ajo_database_finalizer, NULL, NULL, NULL }, ajo_statement_definition = { "AjoSqliteStatement", ajo_statement_finalizer, ajo_statement_mark, NULL, NULL }, ajo_iterator_definition = { "AjoSqliteIterator", ajo_iterator_finalizer, ajo_iterator_mark, NULL, NULL };
static int ajo_sqlite_register(JSContext *ctx, JSClassID id, const JSClassDef *definition, const JSCFunctionListEntry *functions, int count) {
	JSRuntime *runtime = JS_GetRuntime(ctx); JSValue prototype; if (!JS_IsRegisteredClass(runtime, id) && JS_NewClass(runtime, id, definition) < 0) { return -1; } prototype = JS_NewObject(ctx); if (JS_IsException(prototype) || JS_SetPropertyFunctionList(ctx, prototype, functions, count) < 0) { JS_FreeValue(ctx, prototype); return -1; } JS_SetClassProto(ctx, id, prototype); return 0;
}
static int ajo_sqlite_exports(JSContext *ctx, JSModuleDef *module) {
	return JS_SetModuleExport(ctx, module, AJO_SQLITE_DEFAULT_EXPORT, JS_NewCFunction(ctx, ajo_sqlite_open, "open", 2)) < 0 ||
		JS_SetModuleExport(ctx, module, AJO_SQLITE_BACKUP_EXPORT, JS_NewCFunction(ctx, ajo_sqlite_backup, AJO_SQLITE_BACKUP_EXPORT, 2)) < 0 ? -1 : 0;
}
JSModuleDef *ajo_sqlite_module_init(JSContext *ctx) {
	JSRuntime *runtime = JS_GetRuntime(ctx);
	if (!ajo_sqlite_database_class) {
		JS_NewClassID(runtime, &ajo_sqlite_database_class);
		JS_NewClassID(runtime, &ajo_sqlite_statement_class);
		JS_NewClassID(runtime, &ajo_sqlite_iterator_class);
	}
	if (ajo_sqlite_register(ctx, ajo_sqlite_database_class, &ajo_database_definition,
		ajo_database_functions, sizeof(ajo_database_functions) / sizeof(*ajo_database_functions)) < 0 ||
		ajo_sqlite_register(ctx, ajo_sqlite_statement_class, &ajo_statement_definition,
			ajo_statement_functions, sizeof(ajo_statement_functions) / sizeof(*ajo_statement_functions)) < 0 ||
		ajo_sqlite_register(ctx, ajo_sqlite_iterator_class, &ajo_iterator_definition,
			ajo_iterator_functions, sizeof(ajo_iterator_functions) / sizeof(*ajo_iterator_functions)) < 0) {
		return NULL;
	}
	return JS_NewCModule(ctx, AJO_SQLITE_MODULE, ajo_sqlite_exports);
}
