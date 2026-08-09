#ifndef AJO_ARTIFACT_H
#define AJO_ARTIFACT_H
/* The engine pin: artifact and runtime versions lock together (D2).
   Bump on any vendor tag or bytecode-affecting config change. */
#define AJO_ENGINE_PIN "quickjs-ng-0.16.1-bc27"
#define AJO_ARTIFACT_STRING_LIMIT 4096
#define AJO_ARTIFACT_ITEM_LIMIT 65535
#define AJO_ARTIFACT_CAPABILITY_LIMIT 256
#endif
