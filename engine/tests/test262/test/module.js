/*---
description: Gate 2A module, live-binding, and top-level-await fixture
flags: [module]
features: [top-level-await]
---*/

import { bump, value } from './module_FIXTURE.js';

assert.sameValue(value, 1);
bump();
await Promise.resolve();
assert.sameValue(value, 2);
