#ifndef AJO_CONTEXT_H
#define AJO_CONTEXT_H

#include "quickjs.h"

/* Adds the production intrinsic set to a borrowed raw context. */
static inline int ajo_context_add_intrinsics(JSContext *ctx)
{
	return JS_AddIntrinsicBaseObjects(ctx) || JS_AddIntrinsicDate(ctx) ||
		JS_AddIntrinsicRegExp(ctx) || JS_AddIntrinsicJSON(ctx) ||
		JS_AddIntrinsicProxy(ctx) || JS_AddIntrinsicMapSet(ctx) ||
		JS_AddIntrinsicTypedArrays(ctx) || JS_AddIntrinsicPromise(ctx);
}

#endif
