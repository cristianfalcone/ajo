if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function run2(n) {
	var obj = { a: 1, b: 2 };
	var sum = 0;
	for (var i = 0; i < n; i = i + 1) {
		sum = sum + obj.a;
		sum = sum + obj.b;
	}
	return sum;
}

function run4(n) {
	var obj = { a: 1, b: 2, c: 3, d: 4 };
	var sum = 0;
	for (var i = 0; i < n; i = i + 1) {
		sum = sum + obj.a;
		sum = sum + obj.b;
		sum = sum + obj.c;
		sum = sum + obj.d;
	}
	return sum;
}

function run6(n) {
	var obj = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6 };
	var sum = 0;
	for (var i = 0; i < n; i = i + 1) {
		sum = sum + obj.a;
		sum = sum + obj.b;
		sum = sum + obj.c;
		sum = sum + obj.d;
		sum = sum + obj.e;
		sum = sum + obj.f;
	}
	return sum;
}

function run8(n) {
	var obj = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 };
	var sum = 0;
	for (var i = 0; i < n; i = i + 1) {
		sum = sum + obj.a;
		sum = sum + obj.b;
		sum = sum + obj.c;
		sum = sum + obj.d;
		sum = sum + obj.e;
		sum = sum + obj.f;
		sum = sum + obj.g;
		sum = sum + obj.h;
	}
	return sum;
}

function run12(n) {
	var obj = {
		a: 1, b: 2, c: 3, d: 4, e: 5, f: 6,
		g: 7, h: 8, i: 9, j: 10, k: 11, l: 12
	};
	var sum = 0;
	for (var i = 0; i < n; i = i + 1) {
		sum = sum + obj.a;
		sum = sum + obj.b;
		sum = sum + obj.c;
		sum = sum + obj.d;
		sum = sum + obj.e;
		sum = sum + obj.f;
		sum = sum + obj.g;
		sum = sum + obj.h;
		sum = sum + obj.i;
		sum = sum + obj.j;
		sum = sum + obj.k;
		sum = sum + obj.l;
	}
	return sum;
}

function run16(n) {
	var obj = {
		a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8,
		i: 9, j: 10, k: 11, l: 12, m: 13, n: 14, o: 15, p: 16
	};
	var sum = 0;
	for (var i = 0; i < n; i = i + 1) {
		sum = sum + obj.a;
		sum = sum + obj.b;
		sum = sum + obj.c;
		sum = sum + obj.d;
		sum = sum + obj.e;
		sum = sum + obj.f;
		sum = sum + obj.g;
		sum = sum + obj.h;
		sum = sum + obj.i;
		sum = sum + obj.j;
		sum = sum + obj.k;
		sum = sum + obj.l;
		sum = sum + obj.m;
		sum = sum + obj.n;
		sum = sum + obj.o;
		sum = sum + obj.p;
	}
	return sum;
}

var total = 0;
total = total + run2(1200000);
total = total + run4(1000000);
total = total + run6(800000);
total = total + run8(600000);
total = total + run12(400000);
total = total + run16(300000);
print(total);
