if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function increment(value) {
	return value + 1;
}

function buildChain(length, seed) {
	var promise = Promise.resolve(seed);
	for (var i = 0; i < length; i = i + 1) {
		promise = promise.then(increment);
	}
	return promise;
}

var remainingBatches = 200;
var batchSize = 100;
var total = 0;

function runBatch() {
	buildChain(batchSize, total).then(function(value) {
		total = value;
		remainingBatches = remainingBatches - 1;
		if (remainingBatches === 0) {
			print(total);
			return;
		}
		runBatch();
	});
}

runBatch();
