if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var size = 256;
var data = new Uint32Array(size);
for (var i = 0; i < size; i = i + 1) {
	data[i] = ((i * 17) + 3) >>> 0;
}

function run(iterations) {
	var checksum = 0;
	for (var iter = 0; iter < iterations; iter = iter + 1) {
		var hot = iter & 255;
		data[hot] = (data[hot] + iter) >>> 0;

		var sum = 0;
		for (var j = 0; j < data.length; j = j + 1) {
			sum = (sum + data[j]) >>> 0;
		}
		checksum = (checksum + sum) >>> 0;
	}
	return checksum >>> 0;
}

print(run(20000));
