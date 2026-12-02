/*---
description: Gate 2A sealed dynamic-import fixture
flags: [async]
features: [dynamic-import]
---*/

import('./dynamic_FIXTURE.js').then(namespace => {
  assert.sameValue(namespace.value, 42);
}).then($DONE, $DONE);
