if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function sumReducer(acc, value) {
	return acc + value;
}

function isEven(value) {
	return (value & 1) === 0;
}

function tally(value) {
	callbackSink = callbackSink + (value & 1);
}

var callbackSink = 0;

function run(n) {
	var data = [1, 2, 3, 4, 5, 6, 7, 8];
	var total = 0;
	callbackSink = 0;
	for (var i = 0; i < n; i = i + 1) {
		data[0] = i & 7;
		data.forEach(tally);
		total = total + data.reduce(sumReducer, 0);
		total = total + data.find(isEven);
		total = total + data.findIndex(isEven);
		if (data.some(isEven)) {
			total = total + 1;
		}
		if (data.every(isEven)) {
			total = total + 100;
		}
	}
	return total + callbackSink;
}

print(run(10000));
