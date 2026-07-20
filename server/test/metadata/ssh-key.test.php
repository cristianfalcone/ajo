<?php

require_once __DIR__ . '/ssh-key.php';

function fail(string $message): never
{
    fwrite(STDERR, "[ajo] [error] $message\n");
    exit(1);
}

if (($argv[1] ?? '') === 'environment-probe') {
    register_shutdown_function(static function (): void {
        fwrite(STDERR, '[ajo-test-http-status] ' . http_response_code() . "\n");
    });
    ajo_test_ssh_public_key();
    exit(0);
}

function runEnvironmentProbe(?string $value): array
{
    $environment = getenv();
    if (!is_array($environment)) {
        $environment = [];
    }
    if ($value === null) {
        unset($environment['AJO_TEST_SSH_PUBLIC_KEY']);
    } else {
        $environment['AJO_TEST_SSH_PUBLIC_KEY'] = $value;
    }

    $descriptors = [
        0 => ['pipe', 'r'],
        1 => ['pipe', 'w'],
        2 => ['pipe', 'w'],
    ];
    $process = proc_open(
        [PHP_BINARY, __FILE__, 'environment-probe'],
        $descriptors,
        $pipes,
        __DIR__,
        $environment
    );
    if (!is_resource($process)) {
        fail('cannot start metadata SSH key environment probe');
    }

    fclose($pipes[0]);
    $stdout = stream_get_contents($pipes[1]);
    fclose($pipes[1]);
    $stderr = stream_get_contents($pipes[2]);
    fclose($pipes[2]);
    $status = proc_close($process);

    return [$status, $stdout, $stderr];
}

$blob = pack('N', 11) . 'ssh-ed25519' . pack('N', 32) . random_bytes(32);
$validPublicKey = 'ssh-ed25519 ' . base64_encode($blob);

if (ajo_test_validate_ssh_public_key($validPublicKey) !== $validPublicKey) {
    fail('valid Ed25519 public key changed during validation');
}

$invalidPublicKeys = [
    null,
    '',
    'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ==',
    'ssh-ed25519 not-base64!',
    "ssh-ed25519 AAAA\nsecond-line",
    'ssh-ed25519 ' . base64_encode('wrong binary payload'),
];

foreach ($invalidPublicKeys as $invalidPublicKey) {
    try {
        ajo_test_validate_ssh_public_key($invalidPublicKey);
    } catch (UnexpectedValueException $error) {
        if ($error->getMessage() !== 'metadata test SSH public key is unavailable') {
            fail('invalid-key diagnostic changed');
        }
        continue;
    }
    fail('invalid SSH public key was accepted');
}

$invalidEnvironmentValue = 'invalid-' . str_repeat('x', 32);
foreach ([[null, 'missing'], [$invalidEnvironmentValue, 'invalid']] as [$value, $label]) {
    [$status, $stdout, $stderr] = runEnvironmentProbe($value);
    if ($status === 0) {
        fail("$label environment key was accepted");
    }
    if ($stdout !== '') {
        fail("$label environment key produced a response body");
    }
    if (!str_contains($stderr, '[ajo] [error] metadata test SSH public key is unavailable')) {
        fail("$label environment key did not produce the safe diagnostic");
    }
    if (!str_contains($stderr, '[ajo-test-http-status] 500')) {
        fail("$label environment key did not set HTTP status 500");
    }
    if ($value !== null && str_contains($stderr, $value)) {
        fail('invalid environment key leaked through diagnostics');
    }
}

putenv("AJO_TEST_SSH_PUBLIC_KEY=$validPublicKey");
if (ajo_test_ssh_public_key() !== $validPublicKey) {
    fail('environment public key changed during validation');
}

fwrite(STDOUT, "[ajo] metadata SSH public key tests passed\n");
