/*---
description: Gate 2A async fixture
flags: [async, onlyStrict]
features: [Promise]
---*/

Promise.resolve().then($DONE, $DONE);
