#ifndef AJO_ARTIFACT_H
#define AJO_ARTIFACT_H
/* The engine pin: artifact and runtime versions lock together. Bump on any
   vendor tag, bytecode-affecting config change, or runtime:* surface change
   (module or export added, removed or renamed in modules.h);
   scripts/surface.test.sh holds the recorded pin/surface pair. */
#define AJO_ENGINE_PIN "quickjs-ng-0.16.1-bc27-2"
#define AJO_ARTIFACT_STRING_LIMIT 4096
#define AJO_ARTIFACT_ITEM_LIMIT 65535
#define AJO_ARTIFACT_CAPABILITY_LIMIT 256

/* The scan families are an artifact-format contract. The support bit names
   the current parserless runtime profile; the compiler still records unsupported use
   so ajo can reject it before opening bytecode. */
#define AJO_ARTIFACT_FEATURES(X) \
	X(ARRAY_FROM_ASYNC, "array-from-async", 1) \
	X(ATOMICS, "atomics-shared-array-buffer", 1) \
	X(DISPOSABLE_STACK, "disposable-stack", 1) \
	X(DISPOSAL_SYMBOLS, "disposal-symbols", 1) \
	X(DYNAMIC_CODE, "dynamic-code", 0) \
	X(ITERATOR_HELPERS, "iterator-helpers", 1) \
	X(WEAK_REF, "weakref-finalization-registry", 0)

typedef enum {
#define AJO_FEATURE_ENUM(identifier, name, supported) AJO_FEATURE_##identifier,
	AJO_ARTIFACT_FEATURES(AJO_FEATURE_ENUM)
#undef AJO_FEATURE_ENUM
	AJO_FEATURE_COUNT
} AjoArtifactFeature;
#endif
