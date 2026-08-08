if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var text = '{"a":"alpha","b":"beta","c":3,"d":4,"e":"epsilon","f":"zeta","g":true,"h":false,"i":null,"j":10,"k":"kappa","l":12,"m":"mu","n":14,"o":"omicron","p":16}';

function run(n) {
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		var obj = JSON.parse(text);
		total = total
			+ obj.a.length
			+ obj.b.charCodeAt(0)
			+ obj.c
			+ obj.d
			+ obj.e.length
			+ (obj.g ? 11 : 13)
			+ (obj.h ? 17 : 19)
			+ (obj.i === null ? 23 : 29)
			+ obj.j
			+ obj.k.length
			+ obj.l
			+ obj.m.length
			+ obj.n
			+ obj.o.charCodeAt(1)
			+ obj.p;
	}
	return total;
}

print(run(30000));
