<?php

declare(strict_types=1);

function respond(
    int $status,
    string $reason,
    string $body,
    array $headers = [],
    int $exitStatus = 0
): never
{
    $response = "HTTP/1.0 $status $reason\r\n";
    $headers[] = 'Content-Type: text/plain';
    $headers[] = 'Content-Length: ' . strlen($body);
    $headers[] = 'Connection: close';
    foreach ($headers as $header) {
        $response .= "$header\r\n";
    }
    $response .= "\r\n$body";
    while ($response !== '') {
        $written = fwrite(STDOUT, $response);
        if ($written === false || $written === 0) {
            fwrite(STDERR, "[ajo] [error] cannot write metadata response\n");
            exit(1);
        }
        $response = substr($response, $written);
    }
    exit($exitStatus);
}

$mode = getenv('AJO_IMDS_MODE');
if ($mode === false || $mode === '') {
    $mode = 'normal';
}

$modes = ['normal', 'slow', 'oversized', 'malformed', 'missing', 'empty', 'user-data', 'user-data-invalid'];
if (!in_array($mode, $modes, true)) {
    fwrite(STDERR, "[ajo] [error] invalid metadata fixture mode\n");
    respond(500, 'Internal Server Error', "Invalid fixture mode\n", [], 1);
}

$requestLine = fgets(STDIN, 8192);
if ($requestLine === false) {
    respond(400, 'Bad Request', "Bad request\n");
}

if (
    preg_match(
        '/\A([^ ]+) ([^ ]+) HTTP\/[0-9]+\.[0-9]+\r?\n?\z/D',
        $requestLine,
        $request
    ) !== 1
) {
    respond(400, 'Bad Request', "Bad request\n");
}

$method = $request[1];
$path = $request[2];

// Record every request before any allowlist decision, so a request for a path
// outside the contract is observable even though it is refused. This is the
// only evidence that the guest asks for nothing else.
$auditPath = getenv('AJO_IMDS_AUDIT');
if ($auditPath !== false && $auditPath !== '') {
    if (
        file_put_contents(
            $auditPath,
            "$method $path\n",
            FILE_APPEND | LOCK_EX
        ) === false
    ) {
        fwrite(STDERR, "[ajo] [error] cannot record the metadata request\n");
        respond(500, 'Internal Server Error', "Audit unavailable\n", [], 1);
    }
}

if ($method !== 'GET') {
    respond(405, 'Method Not Allowed', "Method not allowed\n", ['Allow: GET']);
}

$leaves = [
    '/metadata/v1/hostname',
    '/metadata/v1/public-keys',
    '/metadata/v1/user-data',
];
if (!in_array($path, $leaves, true)) {
    respond(404, 'Not Found', "Not found\n");
}

if ($mode === 'slow') {
    sleep(4);
}

if ($path === '/metadata/v1/hostname') {
    respond(200, 'OK', 'ajo-server');
}

// A host created without user-data: the service has no such leaf. With it, the
// document the harness wrote, or the shell script a provider habit would pass.
if ($path === '/metadata/v1/user-data') {
    if ($mode === 'user-data') {
        $userData = getenv('AJO_TEST_USER_DATA');
        if ($userData === false || $userData === '') {
            fwrite(STDERR, "[ajo] [error] metadata test user-data is unavailable\n");
            respond(500, 'Internal Server Error', "User data unavailable\n", [], 1);
        }
        respond(200, 'OK', $userData);
    }
    if ($mode === 'user-data-invalid') {
        respond(200, 'OK', "#!/bin/sh\ntouch /root/user-data-ran\n");
    }
    respond(404, 'Not Found', "Not found\n");
}

if ($mode === 'missing') {
    respond(404, 'Not Found', "Not found\n");
}
if ($mode === 'oversized') {
    respond(200, 'OK', str_repeat('x', 131072));
}
if ($mode === 'malformed') {
    respond(200, 'OK', 'not-an-ssh-public-key');
}
if ($mode === 'empty') {
    respond(200, 'OK', '');
}

require_once dirname(__DIR__) . '/ssh-key.php';
try {
    $ownerPublicKey = ajo_test_validate_ssh_public_key(getenv('AJO_TEST_SSH_PUBLIC_KEY'));
} catch (UnexpectedValueException) {
    fwrite(STDERR, "[ajo] [error] metadata test SSH public key is unavailable\n");
    respond(500, 'Internal Server Error', "SSH public key unavailable\n", [], 1);
}
respond(200, 'OK', $ownerPublicKey);
