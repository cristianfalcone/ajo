if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var obj = {
	a: 1,
	b: 2,
	c: 3,
	d: 4,
	e: 5,
	f: 6,
	g: "alpha",
	h: "beta",
	i: true,
	j: false,
	k: null,
	l: 12,
	m: 13,
	n: 14,
	o: 15,
	p: 16
};

function run(n) {
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		obj.a = i;
		obj.b = i + 1;
		obj.i = (i % 2) === 0;
		var text = JSON.stringify(obj);
		total = total + text.length + text.charCodeAt(1) + text.charCodeAt(text.length - 2);
	}
	return total;
}

print(run(30000));
