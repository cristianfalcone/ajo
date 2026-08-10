/*---
description: Gate 2A strict-script fixture
flags: [onlyStrict]
---*/

assert.throws(ReferenceError, function () {
	gate2aStrictLeak = 1;
});
