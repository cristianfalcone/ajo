if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		var obj = new Object();
		obj.a = i;
		obj.b = i + 1;
		obj.c = i + 2;
		obj.d = i + 3;
		s = s + obj.a + obj.d;
	}
	return s;
}
print(run(300000));
