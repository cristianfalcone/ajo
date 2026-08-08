if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var batchCount = 200;
var batchSize = 1000;
var total = 0;
var index = 0;
var pending = 0;
var completedBatches = 0;

function worker() {
	total = total + (index & 7);
	index = index + 1;
	pending = pending - 1;
	if (pending !== 0) {
		return;
	}

	completedBatches = completedBatches + 1;
	if (completedBatches === batchCount) {
		print(total);
		return;
	}

	scheduleBatch();
}

function scheduleBatch() {
	pending = batchSize;
	for (var i = 0; i < batchSize; i = i + 1) {
		queueMicrotask(worker);
	}
}

scheduleBatch();
