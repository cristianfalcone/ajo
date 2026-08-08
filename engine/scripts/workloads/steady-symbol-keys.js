if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var left = Symbol("left");
var right = Symbol("right");

function run(n) {
	var obj = {};
	var total = 0;
	obj[left] = 1;
	obj[right] = 2;
	for (var i = 0; i < n; i = i + 1) {
		obj[left] = obj[left] + 1;
		total = total + obj[left] + obj[right];
	}
	return total;
}

print(run(100000));
