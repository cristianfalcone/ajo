if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var s = "abcdefghijklmnopqrstuvwxyz0123456789";
	var out = 0;
	for (var i = 0; i < n; i = i + 1) {
		out = out + s.slice(3, 19).length;
	}
	return out;
}
print(run(800000));
