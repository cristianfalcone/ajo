if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
var proto = {};
function run(n) {
	var obj = Object.create(proto);
	obj.a = 1;
	obj.b = 2;
	obj.c = 3;
	obj.d = 4;
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		s = s + obj.a;
		s = s + obj.b;
		s = s + obj.c;
		s = s + obj.d;
	}
	return s;
}
print(run(1000000));
