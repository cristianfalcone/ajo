#include <limits.h>
#include <stdio.h>
#include <unistd.h>
#include "quickjs.h"
#include "quickjs-libc.h"
static void ajo_dump_exception(JSContext *ctx, const char *path)
{
	JSValue exception = JS_GetException(ctx);
	const char *text = JS_ToCString(ctx, exception);
	fprintf(stderr, "[ajo] [error] %s: %s\n", path,
		text ? text : "JavaScript exception");
	JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, exception);
}
static int ajo_emit(FILE *file, const uint8_t *bytes, size_t length)
{
	size_t index;
	if (fputs("const unsigned char ajo_prelude_bytecode[] = {\n", file) == EOF) {
		return -1;
	}
	for (index = 0; index < length; index++) {
		if (!(index % 12) && fputc('\t', file) == EOF) {
			return -1;
		}
		if (fprintf(file, "0x%02x%s", (unsigned int)bytes[index],
			index + 1 == length ? "" : ",") < 0) {
			return -1;
		}
		if (fputc(index % 12 == 11 || index + 1 == length ? '\n' : ' ', file) == EOF) {
			return -1;
		}
	}
	return fprintf(file, "};\nconst unsigned int ajo_prelude_bytecode_len = %u;\n",
		(unsigned int)length) < 0 ? -1 : 0;
}
int main(int argc, char **argv)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL;
	JSValue value = JS_UNDEFINED;
	uint8_t *source = NULL, *bytes = NULL;
	size_t source_length, bytecode_length = 0;
	FILE *output = NULL;
	int failed, status = 1;
	if (argc != 3) {
		fprintf(stderr, "usage: ajo-engine-precompiler <script.js> <output.c>\n");
		return 1;
	}
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContext(runtime) : NULL;
	if (!ctx) { fprintf(stderr, "[ajo] [error] cannot create compiler context\n"); goto done; }
	source = js_load_file(ctx, &source_length, argv[1]);
	if (!source) { fprintf(stderr, "[ajo] [error] cannot read %s\n", argv[1]); goto done; }
	value = JS_Eval(ctx, (char *)source, source_length, argv[1],
		JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
	js_free(ctx, source);
	source = NULL;
	if (JS_IsException(value)) { ajo_dump_exception(ctx, argv[1]); goto done; }
	bytes = JS_WriteObject(ctx, &bytecode_length, value, JS_WRITE_OBJ_BYTECODE);
	if (!bytes || bytecode_length > UINT_MAX) {
		fprintf(stderr, "[ajo] [error] cannot serialize %s\n", argv[1]);
		goto done;
	}
	output = fopen(argv[2], "wb");
	if (!output) { fprintf(stderr, "[ajo] [error] cannot write %s\n", argv[2]); goto done; }
	failed = ajo_emit(output, bytes, bytecode_length);
	if (fclose(output)) { failed = 1; }
	output = NULL;
	if (failed) {
		fprintf(stderr, "[ajo] [error] cannot write %s\n", argv[2]);
		unlink(argv[2]);
		goto done;
	}
	status = 0;
done:
	if (output) { fclose(output); }
	if (ctx) {
		js_free(ctx, source);
		js_free(ctx, bytes);
		JS_FreeValue(ctx, value);
		JS_FreeContext(ctx);
	}
	if (runtime) { JS_FreeRuntime(runtime); }
	return status;
}
