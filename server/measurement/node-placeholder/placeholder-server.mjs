import { createServer } from 'node:http';

const socketPath = '/run/ajo-placeholder/app.sock';

// Measurement placeholder only; the real application bundle lives elsewhere.
const responseBody = 'ajo-server Node measurement placeholder\n';

process.umask(0o117);

const server = createServer((_request, response) => {
	response.writeHead(200, {
		'cache-control': 'no-store',
		'content-length': Buffer.byteLength(responseBody),
		'content-type': 'text/plain; charset=utf-8',
	});
	response.end(responseBody);
});

server.on('error', (error) => {
	console.error(`[ajo] [error] placeholder server failed: ${error.message}`);
	process.exitCode = 1;
});

server.listen(socketPath);

function stop() {
	server.close();
}

process.once('SIGINT', stop);
process.once('SIGTERM', stop);
