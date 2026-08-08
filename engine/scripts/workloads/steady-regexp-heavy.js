if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var corpus = "alpha-123 beta_456 gamma789 delta-42 epsilon007 alpha-314 beta_271";

function run(n) {
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		var re = new RegExp("(alpha|beta|gamma|delta|epsilon)[-_]?(\\d+)", (i & 1) === 0 ? "g" : "");
		var match = re.exec(corpus);
		if (match) {
			total = total + match[0].length + match[1].length + match[2].length;
		}
		total = total + corpus.replace(re, "$1:$2").length;
		total = total + corpus.split(re).length;
	}
	return total;
}

print(run(12000));
