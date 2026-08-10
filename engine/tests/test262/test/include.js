/*---
description: Gate 2A harness-include fixture
includes: [propertyHelper.js]
flags: [onlyStrict]
---*/

var subject = { value: 42 };
verifyProperty(subject, 'value', {
	value: 42,
	writable: true,
	enumerable: true,
	configurable: true,
});
