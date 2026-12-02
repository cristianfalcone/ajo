<?php
// Deterministic fake of the exact Drive/OAuth surface the coordinator uses,
// served with `php -S 127.0.0.1:<port> tests/fake-drive.php`. State lives
// under FAKE_DRIVE_ROOT. Test knobs are plain files inside that root:
//   revoked            -> every token refresh answers invalid_grant
//   corrupt/<file-id>  -> media readback of that object flips its first byte
declare(strict_types=1);

$root = getenv('FAKE_DRIVE_ROOT');
if ($root === false || $root === '' || !is_dir($root)) {
	http_response_code(500);
	exit;
}
foreach (['blob', 'meta', 'session', 'corrupt'] as $part) {
	if (!is_dir("$root/$part")) {
		mkdir("$root/$part", 0700, true);
	}
}

function reply(int $status, array $payload = [], array $headers = []): void {
	foreach ($headers as $name => $value) {
		header("$name: $value");
	}
	// After a Location header PHP rewrites the status to 302, so the code
	// is asserted last.
	http_response_code($status);
	if ($payload) {
		header('Content-Type: application/json');
		echo json_encode($payload);
	}
	exit;
}

function meta_path(string $root, string $id): string {
	if (!preg_match('/^[A-Za-z0-9_-]{10,128}$/', $id)) {
		reply(404);
	}
	return "$root/meta/$id.json";
}

function load_meta(string $root, string $id): array {
	$path = meta_path($root, $id);
	if (!is_file($path)) {
		reply(404);
	}
	return json_decode((string)file_get_contents($path), true);
}

function file_payload(string $root, array $meta): array {
	$blob = "$root/blob/{$meta['id']}";
	$bytes = is_file($blob) ? (string)file_get_contents($blob) : '';
	return [
		'id' => $meta['id'],
		'name' => $meta['name'],
		'mimeType' => $meta['mimeType'] ?? 'application/octet-stream',
		'size' => (string)strlen($bytes),
		'sha256Checksum' => hash('sha256', $bytes),
		'md5Checksum' => md5($bytes),
		'version' => (string)$meta['version'],
		'parents' => $meta['parents'],
		'trashed' => false,
		'isAppAuthorized' => true,
		'appProperties' => $meta['appProperties'],
		'capabilities' => ['canDownload' => true],
	];
}

$method = $_SERVER['REQUEST_METHOD'];
$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
$query = [];
parse_str((string)parse_url($_SERVER['REQUEST_URI'], PHP_URL_QUERY), $query);

if ($method === 'POST' && $path === '/device/code') {
	reply(200, [
		'device_code' => 'fake-device-code-test-only',
		'user_code' => 'FAKE-CODE',
		'verification_url' => 'https://www.google.com/device',
		'expires_in' => 300,
		'interval' => 1,
	]);
}

if ($method === 'POST' && $path === '/token') {
	$form = [];
	parse_str((string)file_get_contents('php://input'), $form);
	$seconds = (int)(getenv('FAKE_DRIVE_TOKEN_SECONDS') ?: 3600);
	$grant = $form['grant_type'] ?? '';
	if ($grant === 'refresh_token') {
		if (is_file("$root/revoked")) {
			reply(400, ['error' => 'invalid_grant']);
		}
		reply(200, [
			'access_token' => 'fake-access-test-only',
			'token_type' => 'Bearer',
			'expires_in' => $seconds,
		]);
	}
	if ($grant === 'urn:ietf:params:oauth:grant-type:device_code') {
		if (($form['device_code'] ?? '') !== 'fake-device-code-test-only') {
			reply(400, ['error' => 'invalid_grant']);
		}
		// The owner "consents" on the second poll, so the pending branch of
		// the ceremony runs at least once.
		$polls_path = "$root/device-polls";
		$polls = is_file($polls_path) ? (int)file_get_contents($polls_path) : 0;
		$polls += 1;
		file_put_contents($polls_path, (string)$polls);
		if ($polls < 2) {
			reply(428, ['error' => 'authorization_pending']);
		}
		reply(200, [
			'access_token' => 'fake-access-test-only',
			'refresh_token' => 'fake-refresh-test-only',
			'token_type' => 'Bearer',
			'scope' => 'https://www.googleapis.com/auth/drive.file',
			'expires_in' => $seconds,
		]);
	}
	reply(400, ['error' => 'unsupported_grant_type']);
}

if ($method === 'GET' && $path === '/drive/v3/about') {
	// The permission knob impersonates a consent completed by a different
	// Google account, so pinned reconnection must refuse it.
	$permission = 'fake-permission-test-only';
	if (is_file("$root/permission")) {
		$permission = trim((string)file_get_contents("$root/permission"));
	}
	reply(200, ['user' => ['me' => true, 'permissionId' => $permission]]);
}

if ($method === 'GET' && $path === '/drive/v3/files/generateIds') {
	$counter = 0;
	$counter_path = "$root/counter";
	if (is_file($counter_path)) {
		$counter = (int)file_get_contents($counter_path);
	}
	$counter += 1;
	file_put_contents($counter_path, (string)$counter);
	reply(200, ['ids' => [sprintf('fake0id%013d', $counter)]]);
}

if ($method === 'POST' && $path === '/drive/v3/files') {
	$body = json_decode((string)file_get_contents('php://input'), true);
	if (!is_array($body) || !isset($body['id'], $body['name'], $body['mimeType'])) {
		reply(400);
	}
	$id = $body['id'];
	$meta_file = meta_path($root, $id);
	if (is_file($meta_file)) {
		reply(409);
	}
	file_put_contents($meta_file, json_encode([
		'id' => $id,
		'name' => $body['name'],
		'mimeType' => $body['mimeType'],
		'parents' => $body['parents'] ?? [],
		'appProperties' => $body['appProperties'] ?? [],
		'total' => 0,
		'version' => 1,
		'complete' => true,
	]));
	reply(200, [
		'id' => $id,
		'mimeType' => $body['mimeType'],
		'appProperties' => $body['appProperties'] ?? [],
		'isAppAuthorized' => true,
	]);
}

if ($method === 'POST' && $path === '/upload/drive/v3/files') {
	$body = json_decode((string)file_get_contents('php://input'), true);
	if (!is_array($body) || !isset($body['id'], $body['name'], $body['parents'])) {
		reply(400);
	}
	$id = $body['id'];
	$meta_file = meta_path($root, $id);
	if (is_file($meta_file)) {
		$existing = load_meta($root, $id);
		if ($existing['complete']) {
			reply(409);
		}
	}
	$total = (int)($_SERVER['HTTP_X_UPLOAD_CONTENT_LENGTH'] ?? 0);
	file_put_contents($meta_file, json_encode([
		'id' => $id,
		'name' => $body['name'],
		'parents' => $body['parents'],
		'appProperties' => $body['appProperties'] ?? [],
		'total' => $total,
		'version' => 1,
		'complete' => false,
	]));
	file_put_contents("$root/blob/$id", '');
	$session = bin2hex(random_bytes(8));
	file_put_contents("$root/session/$session", $id);
	$host = $_SERVER['HTTP_HOST'];
	reply(200, ['kind' => 'started'], ['Location' => "http://$host/upload/session/$session"]);
}

if ($method === 'PUT' && preg_match('#^/upload/session/([0-9a-f]{16})$#', (string)$path, $found)) {
	$session_path = "$root/session/{$found[1]}";
	if (!is_file($session_path)) {
		reply(404);
	}
	$id = trim((string)file_get_contents($session_path));
	$meta = load_meta($root, $id);
	$blob = "$root/blob/$id";
	$committed = is_file($blob) ? filesize($blob) : 0;
	$range = (string)($_SERVER['HTTP_CONTENT_RANGE'] ?? '');
	$total = (int)$meta['total'];
	$respond_progress = function () use ($meta, $committed, $total, $root, $id) {
		if ($committed >= $total && $total > 0) {
			$meta['complete'] = true;
			file_put_contents(meta_path($root, $id), json_encode($meta));
			reply(200, file_payload($root, $meta));
		}
		$headers = $committed > 0 ? ['Range' => 'bytes=0-' . ($committed - 1)] : [];
		reply(308, [], $headers);
	};
	if (preg_match('#^bytes \*/([0-9]+)$#', $range)) {
		$respond_progress();
	}
	if (!preg_match('#^bytes ([0-9]+)-([0-9]+)/([0-9]+)$#', $range, $parts)) {
		reply(400);
	}
	[, $start, $end, $declared] = $parts;
	$chunk = (string)file_get_contents('php://input');
	if ((int)$declared !== $total || (int)$start !== $committed ||
		strlen($chunk) !== (int)$end - (int)$start + 1) {
		reply(400);
	}
	file_put_contents($blob, $chunk, FILE_APPEND);
	$committed = (int)$end + 1;
	if ($committed >= $total) {
		$meta['complete'] = true;
		file_put_contents(meta_path($root, $id), json_encode($meta));
		reply(200, file_payload($root, $meta));
	}
	reply(308, [], ['Range' => "bytes=0-$end"]);
}

if ($method === 'DELETE' && preg_match('#^/drive/v3/files/([A-Za-z0-9_-]+)$#', (string)$path, $found)) {
	// The fail-delete knob makes exactly one removal answer 500, so an
	// interrupted retirement pass must prove it retries idempotently.
	if (is_file("$root/fail-delete")) {
		unlink("$root/fail-delete");
		reply(500);
	}
	$id = $found[1];
	$meta_file = meta_path($root, $id);
	if (!is_file($meta_file)) {
		reply(404);
	}
	unlink($meta_file);
	if (is_file("$root/blob/$id")) {
		unlink("$root/blob/$id");
	}
	reply(204);
}

if ($method === 'GET' && $path === '/drive/v3/files') {
	// files.list scoped to one parent, paginated in small pages so a client
	// that drops a nextPageToken misses objects and fails its closure.
	$q = (string)($query['q'] ?? '');
	if (!preg_match("/^'([A-Za-z0-9_-]{10,128})' in parents and trashed = false$/", $q, $parts)) {
		reply(400);
	}
	$parent = $parts[1];
	$ids = [];
	foreach (glob("$root/meta/*.json") as $meta_file) {
		$meta = json_decode((string)file_get_contents($meta_file), true);
		if (in_array($parent, $meta['parents'] ?? [], true) && ($meta['complete'] ?? false)) {
			$ids[] = $meta['id'];
		}
	}
	sort($ids);
	$page_size = 2;
	$offset = (int)($query['pageToken'] ?? 0);
	$slice = array_slice($ids, $offset, $page_size);
	$files = [];
	foreach ($slice as $id) {
		$files[] = file_payload($root, load_meta($root, $id));
	}
	$payload = ['incompleteSearch' => false, 'files' => $files];
	// The truncate knob silently drops every later page -- the exact server
	// failure pagination cannot detect, which only a closure check catches.
	if ($offset + $page_size < count($ids) && !is_file("$root/truncate-listing")) {
		$payload['nextPageToken'] = (string)($offset + $page_size);
	}
	reply(200, $payload);
}

if ($method === 'GET' && preg_match('#^/drive/v3/files/([A-Za-z0-9_-]+)$#', (string)$path, $found)) {
	$id = $found[1];
	$meta = load_meta($root, $id);
	if (($query['alt'] ?? '') === 'media') {
		$bytes = (string)file_get_contents("$root/blob/$id");
		if (is_file("$root/corrupt/$id") && strlen($bytes) > 0) {
			$bytes[0] = chr(ord($bytes[0]) ^ 0xff);
		}
		$total = strlen($bytes);
		$range = (string)($_SERVER['HTTP_RANGE'] ?? '');
		if (preg_match('/^bytes=([0-9]+)-([0-9]+)$/', $range, $parts)) {
			$start = (int)$parts[1];
			$end = min((int)$parts[2], $total - 1);
			if ($start > $end) {
				reply(416);
			}
			http_response_code(206);
			header('Content-Type: application/octet-stream');
			header("Content-Range: bytes $start-$end/$total");
			echo substr($bytes, $start, $end - $start + 1);
			exit;
		}
		http_response_code(200);
		header('Content-Type: application/octet-stream');
		echo $bytes;
		exit;
	}
	reply(200, file_payload($root, $meta));
}

reply(404);
